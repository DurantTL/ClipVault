import XCTest

@testable import SlateBox

final class VerificationServiceTests: XCTestCase {
  private var directory: URL!
  private let service = VerificationService()

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("clipvault-verify-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func write(_ data: Data, to name: String) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try data.write(to: url)
    return url
  }

  func testFastPassesOnEqualSize() async throws {
    // Fast mode only compares sizes, so equal-size files with different bytes
    // pass. That is why full checksums are the default.
    let source = try write(Data(repeating: 0xAA, count: 2048), to: "src.mp4")
    let destination = try write(Data(repeating: 0xBB, count: 2048), to: "dst.mp4")
    let outcome = try await service.verify(source: source, destination: destination, mode: .fast)
    XCTAssertEqual(outcome.mode, .fast)
    XCTAssertEqual(outcome.bytes, 2048)
    XCTAssertNil(outcome.checksum, "fast mode must not invent a checksum")
  }

  func testFastFailsOnSizeMismatch() async throws {
    let source = try write(Data(repeating: 0xAA, count: 2048), to: "src.mp4")
    let destination = try write(Data(repeating: 0xAA, count: 1024), to: "dst.mp4")
    do {
      try await service.verify(source: source, destination: destination, mode: .fast)
      XCTFail("expected size-mismatch error")
    } catch let error as NSError {
      XCTAssertEqual(error.code, 1)
      XCTAssertEqual(error.localizedDescription, "File size mismatch after copy.")
    }
  }

  func testStrongPassesOnIdenticalContent() async throws {
    // 3 MB exercises the chunked SHA256 loop (1 MB reads) across chunks.
    let data = Data((0..<3_000_000).map { UInt8($0 % 253) })
    let source = try write(data, to: "src.mp4")
    let destination = try write(data, to: "dst.mp4")
    let outcome = try await service.verify(source: source, destination: destination, mode: .strong)
    XCTAssertEqual(outcome.mode, .strong)
    XCTAssertEqual(outcome.bytes, 3_000_000)
    let checksum = try XCTUnwrap(outcome.checksum)
    XCTAssertEqual(checksum.count, 64)
    XCTAssertEqual(checksum, checksum.lowercased())
    XCTAssertTrue(checksum.allSatisfy { $0.isHexDigit })
  }

  func testStrongReturnsStableChecksumAcrossCalls() async throws {
    let data = Data("clipvault-mhl-fixture".utf8)
    let source = try write(data, to: "src.bin")
    let destination = try write(data, to: "dst.bin")
    let first = try await service.verify(source: source, destination: destination, mode: .strong)
    let second = try await service.verify(source: source, destination: destination, mode: .strong)
    XCTAssertEqual(first.checksum, second.checksum)
    XCTAssertEqual(first.checksum?.count, 64)
  }

  func testStrongFailsOnSameSizeDifferentContent() async throws {
    var corrupted = Data((0..<2048).map { UInt8($0 % 253) })
    let source = try write(corrupted, to: "src.mp4")
    corrupted[1024] ^= 0xFF
    let destination = try write(corrupted, to: "dst.mp4")
    do {
      try await service.verify(source: source, destination: destination, mode: .strong)
      XCTFail("expected checksum-mismatch error")
    } catch let error as NSError {
      XCTAssertEqual(error.code, 2)
      XCTAssertEqual(error.localizedDescription, "SHA256 checksum mismatch.")
    }
  }

  func testFailsWhenDestinationMissing() async throws {
    let source = try write(Data(repeating: 0xAA, count: 128), to: "src.mp4")
    let destination = directory.appendingPathComponent("missing.mp4")
    do {
      try await service.verify(source: source, destination: destination, mode: .fast)
      XCTFail("expected fileNoSuchFile")
    } catch let error as CocoaError {
      XCTAssertEqual(error.code, .fileNoSuchFile)
    }
  }

  func testReadBackMatchesChecksumTakenDuringCopy() async throws {
    let data = Data((0..<100_000).map { UInt8($0 % 253) })
    let source = try write(data, to: "src.mp4")
    let destination = directory.appendingPathComponent("dst.mp4")
    let copy = try await StreamingCopyService(chunkSize: 1024).copyFile(
      from: source, to: destination, computeChecksum: true,
      alreadyCopiedBytes: 0, totalBytes: Int64(data.count)) { _ in }

    let outcome = try await service.verify(destination: destination, against: copy)
    let reference = try await service.verify(source: source, destination: destination, mode: .strong)

    XCTAssertEqual(outcome.mode, .strong)
    XCTAssertEqual(outcome.checksum, reference.checksum)
  }

  func testReadBackCatchesDamageAndAChangedOriginal() async throws {
    var data = Data((0..<4096).map { UInt8($0 % 253) })
    let source = try write(data, to: "src.mp4")
    let destination = directory.appendingPathComponent("dst.mp4")
    let copy = try await StreamingCopyService().copyFile(
      from: source, to: destination, computeChecksum: true,
      alreadyCopiedBytes: 0, totalBytes: 4096) { _ in }

    do {
      _ = try await service.verify(
        destination: destination, against: copy, expectedChecksum: String(repeating: "0", count: 64))
      XCTFail("expected a mismatch with the original's checksum")
    } catch {
      XCTAssertTrue(VerificationService.isMismatch(error))
    }

    data[2000] ^= 0xFF
    try data.write(to: destination)
    do {
      _ = try await service.verify(destination: destination, against: copy)
      XCTFail("expected same-size damage to be caught")
    } catch {
      XCTAssertTrue(VerificationService.isMismatch(error))
    }
  }

  func testFullChecksumsAreTheDefaultAndCanBeTurnedOff() throws {
    let suite = "clipvault-verify-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    XCTAssertEqual(VerificationMode.saved(in: defaults), .strong)
    defaults.set("fast", forKey: "verificationMode")
    XCTAssertEqual(VerificationMode.saved(in: defaults), .fast)
  }
}
