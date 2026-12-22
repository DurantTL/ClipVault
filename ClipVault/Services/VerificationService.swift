import CryptoKit
import Foundation

/// Result of a successful verify. Strong mode returns the lowercase hex SHA256;
/// fast mode never invents a checksum (MHL must refuse incomplete hash data).
struct VerificationOutcome: Equatable, Sendable {
  var mode: VerificationMode
  var bytes: Int64
  /// Present only after a successful strong (SHA256) verification.
  var checksum: String?
}

final class VerificationService {
  private let security = SecurityScopedBookmarkManager()

  @discardableResult
  func verify(source: URL, destination: URL, mode: VerificationMode) async throws -> VerificationOutcome {
    try await Task.detached(priority: .utility) { [security] in
      try security.withAccess(to: source) {
        try security.withAccess(to: destination) {
          let fm = FileManager.default
          let start = Date()
          guard fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileNoSuchFile) }
          let s = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
          let d = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -2
          guard s == d else { throw Self.sizeMismatch }
          var checksum: String?
          if mode == .strong {
            let sourceDigest = try Self.sha256(source)
            let destinationDigest = try Self.sha256(destination)
            guard sourceDigest == destinationDigest else { throw Self.checksumMismatch }
            checksum = destinationDigest
          }
          PerformanceLogger.shared.verification(
            mode: mode,
            bytes: Int64(d),
            duration: Date().timeIntervalSince(start)
          )
          return VerificationOutcome(mode: mode, bytes: Int64(d), checksum: checksum)
        }
      }
    }.value
  }

  /// Verifies a copy that was just written, using what the copy read from its
  /// source. When a source checksum was computed the finished file is read back
  /// from the drive and compared with it; the source is not read again.
  /// `expectedChecksum` is the original's checksum when copying a copy (backups).
  func verify(
    destination: URL,
    against copy: StreamingCopyResult,
    expectedChecksum: String? = nil,
    isCancelled: @escaping () -> Bool = { false },
    progress: @escaping @MainActor (Int64) -> Void = { _ in }
  ) async throws -> VerificationOutcome {
    try await Task.detached(priority: .userInitiated) { [security] in
      try await security.withAccessAsync(to: destination) {
        let start = Date()
        guard FileManager.default.fileExists(atPath: destination.path) else { throw CocoaError(.fileNoSuchFile) }
        // A fresh URL, so the size is not one cached before the copy finished.
        let size = try URL(fileURLWithPath: destination.path).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
        guard Int64(size) == copy.sourceSize else { throw Self.sizeMismatch }
        let mode: VerificationMode = copy.sourceChecksum == nil ? .fast : .strong
        if let sourceChecksum = copy.sourceChecksum {
          let handle = try FileHandle(forReadingFrom: destination)
          defer { try? handle.close() }
          DriveIO.bypassCache(handle)
          var hasher = SHA256()
          var checked: Int64 = 0
          while true {
            if isCancelled() || Task.isCancelled { throw CancellationError() }
            let count = try autoreleasepool {
              let data = try handle.read(upToCount: 8 * 1024 * 1024) ?? Data()
              hasher.update(data: data)
              return data.count
            }
            if count == 0 { break }
            checked += Int64(count)
            let position = checked
            await MainActor.run { progress(position) }
          }
          let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
          guard digest == sourceChecksum, digest == expectedChecksum ?? digest else {
            throw Self.checksumMismatch
          }
        }
        PerformanceLogger.shared.verification(
          mode: mode, bytes: Int64(size), duration: Date().timeIntervalSince(start))
        return VerificationOutcome(mode: mode, bytes: Int64(size), checksum: copy.sourceChecksum)
      }
    }.value
  }

  private static var sizeMismatch: NSError {
    NSError(
      domain: "ClipVault", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "File size mismatch after copy."])
  }

  private static var checksumMismatch: NSError {
    NSError(
      domain: "ClipVault", code: 2,
      userInfo: [NSLocalizedDescriptionKey: "SHA256 checksum mismatch."])
  }

  /// True when the copy was read and does not match its source, as opposed to a
  /// disconnected drive or a permission problem.
  static func isMismatch(_ error: Error) -> Bool {
    let error = error as NSError
    return error.domain == "ClipVault" && (error.code == 1 || error.code == 2)
  }

  private static func sha256(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    DriveIO.bypassCache(handle)
    var hasher = SHA256()
    while true {
      let count = try autoreleasepool {
        let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
        hasher.update(data: data)
        return data.count
      }
      if count == 0 { break }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
