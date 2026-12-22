import CryptoKit
import Foundation

/// What a copy read from its source. `sourceChecksum` is computed from the same
/// bytes that were written, so the source is read only once.
struct StreamingCopyResult: Equatable, Sendable {
  var bytes: Int64
  var sourceSize: Int64
  var sourceChecksum: String?
}

/// Best-effort control over where file data is read from and written to. A
/// checksum read back from memory would say nothing about the drive.
enum DriveIO {
  static func bypassCache(_ handle: FileHandle) {
    _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
  }

  /// Asks the drive to store everything written so far. Some filesystems, such
  /// as network shares, do not support this and get an ordinary flush instead.
  static func flush(_ handle: FileHandle) throws {
    if fcntl(handle.fileDescriptor, F_FULLFSYNC) == -1 { try handle.synchronize() }
  }
}

final class StreamingCopyService {
  var isCancelled: () -> Bool = { false }
  var isPaused: () -> Bool = { false }
  private let chunkSize: Int

  init(chunkSize: Int = 8 * 1024 * 1024) {
    self.chunkSize = chunkSize
  }

  static func partialURL(for destination: URL) -> URL {
    destination.deletingLastPathComponent()
      .appendingPathComponent(destination.lastPathComponent + AppBrand.partialFileSuffix)
  }

  static func partialManifestURL(for destination: URL) -> URL {
    destination.deletingLastPathComponent()
      .appendingPathComponent(destination.lastPathComponent + AppBrand.partialManifestSuffix)
  }

  static func hasPartial(for destination: URL) -> Bool {
    FileManager.default.fileExists(atPath: partialURL(for: destination).path)
  }

  func copy(
    from source: URL, to destination: URL, alreadyCopiedBytes: Int64, totalBytes: Int64,
    progress: @escaping @MainActor (Int64) -> Void
  ) async throws -> Int64 {
    try await copyFile(
      from: source, to: destination, computeChecksum: false,
      alreadyCopiedBytes: alreadyCopiedBytes, totalBytes: totalBytes, progress: progress
    ).bytes
  }

  /// Copies a file. With `computeChecksum`, also hashes the source as it is
  /// read and flushes the copy to the drive so it can be read back and checked.
  func copyFile(
    from source: URL, to destination: URL, computeChecksum: Bool,
    alreadyCopiedBytes: Int64, totalBytes: Int64,
    progress: @escaping @MainActor (Int64) -> Void
  ) async throws -> StreamingCopyResult {
    try await Task.detached(priority: .userInitiated) { [chunkSize, isCancelled, isPaused] in
      let partialDestination = Self.partialURL(for: destination)
      let manifestURL = Self.partialManifestURL(for: destination)
      let fm = FileManager.default
      let start = Date()

      guard !fm.fileExists(atPath: destination.path) else {
        throw CocoaError(.fileWriteFileExists)
      }

      let sourceValues = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
      let sourceSize = Int64(sourceValues.fileSize ?? 0)
      let expectedManifest = PartialManifest(
        version: 1,
        sourceSize: sourceSize,
        sourceModificationTime: sourceValues.contentModificationDate?.timeIntervalSince1970,
        sourceFingerprint: try Self.sampledSHA256(of: source, size: sourceSize)
      )
      var copied: Int64 = 0

      if fm.fileExists(atPath: partialDestination.path) {
        let partialSize = Int64((try? partialDestination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let existingManifest = try? Self.readManifest(at: manifestURL)
        if partialSize > 0,
           partialSize < sourceSize,
           let existingManifest,
           Self.matches(existingManifest, expectedManifest) {
          copied = partialSize
        } else {
          try? fm.removeItem(at: partialDestination)
          try? fm.removeItem(at: manifestURL)
        }
      } else {
        try? fm.removeItem(at: manifestURL)
      }

      PerformanceLogger.shared.transferStarted(
        source: source,
        destination: destination,
        resumedBytes: copied
      )

      if !fm.fileExists(atPath: partialDestination.path) {
        guard fm.createFile(atPath: partialDestination.path, contents: nil) else {
          throw CocoaError(.fileWriteUnknown)
        }
        try Self.writeManifest(expectedManifest, to: manifestURL)
      }

      let input = try FileHandle(forReadingFrom: source)
      defer { try? input.close() }
      let output = try FileHandle(forWritingTo: partialDestination)
      defer { try? output.close() }
      var hasher = SHA256()
      if computeChecksum {
        DriveIO.bypassCache(output)
        // Resuming: the part copied earlier still has to be in the checksum, and
        // it must come from the source, not from the partial copy.
        var remaining = copied
        while remaining > 0 {
          if isCancelled() || Task.isCancelled { throw CancellationError() }
          let count = try autoreleasepool {
            let data = try input.read(upToCount: Int(min(Int64(chunkSize), remaining))) ?? Data()
            hasher.update(data: data)
            return data.count
          }
          if count == 0 { break }
          remaining -= Int64(count)
        }
      }
      try input.seek(toOffset: UInt64(copied))
      try output.seekToEnd()

      while true {
        if isCancelled() || Task.isCancelled { throw CancellationError() }
        if isPaused() {
          try output.synchronize()
          repeat {
            try await Task.sleep(nanoseconds: 200_000_000)
            if isCancelled() || Task.isCancelled { throw CancellationError() }
          } while isPaused()
        }
        let count = try autoreleasepool {
          let data = try input.read(upToCount: chunkSize) ?? Data()
          if data.isEmpty { return 0 }
          if computeChecksum { hasher.update(data: data) }
          try output.write(contentsOf: data)
          return data.count
        }
        if count == 0 { break }
        copied += Int64(count)
        let absolute = alreadyCopiedBytes + copied
        await MainActor.run { progress(min(absolute, totalBytes)) }
      }
      if computeChecksum { try DriveIO.flush(output) } else { try output.synchronize() }
      if fm.fileExists(atPath: destination.path) {
        throw CocoaError(.fileWriteFileExists)
      }
      try fm.moveItem(at: partialDestination, to: destination)
      try? fm.removeItem(at: manifestURL)
      PerformanceLogger.shared.transfer(kind: "copy", bytes: copied, duration: Date().timeIntervalSince(start))
      let checksum = computeChecksum
        ? hasher.finalize().map { String(format: "%02x", $0) }.joined() : nil
      return StreamingCopyResult(bytes: copied, sourceSize: sourceSize, sourceChecksum: checksum)
    }.value
  }

  private struct PartialManifest: Codable {
    let version: Int
    let sourceSize: Int64
    let sourceModificationTime: TimeInterval?
    let sourceFingerprint: String
  }

  private static func readManifest(at url: URL) throws -> PartialManifest {
    try JSONDecoder().decode(PartialManifest.self, from: Data(contentsOf: url))
  }

  private static func writeManifest(_ manifest: PartialManifest, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(manifest).write(to: url, options: .atomic)
  }

  private static func matches(_ existing: PartialManifest, _ expected: PartialManifest) -> Bool {
    guard existing.version == expected.version,
          existing.sourceSize == expected.sourceSize,
          existing.sourceFingerprint == expected.sourceFingerprint else {
      return false
    }
    switch (existing.sourceModificationTime, expected.sourceModificationTime) {
    case (nil, nil):
      return true
    case let (lhs?, rhs?):
      return abs(lhs - rhs) < 1
    default:
      return false
    }
  }

  private static func sampledSHA256(of url: URL, size: Int64) throws -> String {
    let sampleSize = 1024 * 1024
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()

    let first = try handle.read(upToCount: sampleSize) ?? Data()
    hasher.update(data: first)

    if size > Int64(sampleSize) {
      let tailOffset = UInt64(max(0, size - Int64(sampleSize)))
      try handle.seek(toOffset: tailOffset)
      let tail = try handle.read(upToCount: sampleSize) ?? Data()
      hasher.update(data: tail)
    }

    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}