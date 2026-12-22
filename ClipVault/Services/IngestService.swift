import Foundation
import os

final class IngestService {
  let verifier = VerificationService()
  let metadata = MetadataService()
  let thumbnails = ThumbnailService()
  let store = ProjectStore()
  let security = SecurityScopedBookmarkManager()
  // Written from the main actor (UI) and read from the detached copy task,
  // so both flags must live behind a lock.
  let controlState = OSAllocatedUnfairLock(initialState: (cancelled: false, paused: false))
  let copyService = StreamingCopyService()
  var isCancelledNow: Bool { controlState.withLock { $0.cancelled } }
  var isPausedNow: Bool { controlState.withLock { $0.paused } }
  func cancel() { controlState.withLock { $0.cancelled = true } }
  func pause() { controlState.withLock { $0.paused = true } }
  func resume() { controlState.withLock { $0.paused = false } }
  /// Receives project state while a copy runs. The library uses it to stay the
  /// only writer of its project file; without one the service saves directly.
  typealias Checkpoint = @MainActor (ClipVaultProject) throws -> Void

  func persist(_ project: ClipVaultProject, _ checkpoint: Checkpoint?) async throws {
    if let checkpoint {
      try await checkpoint(project)
    } else {
      try store.save(project)
    }
  }

  /// Verifies a copy this service just wrote. A copy that does not match is
  /// renamed to `<name>.unverified`, so it is never mistaken for good media and
  /// the next attempt can copy the clip again.
  func verifyCopy(
    _ copy: StreamingCopyResult,
    at destination: URL,
    expectedChecksum: String? = nil,
    progress: @escaping @MainActor (Int64) -> Void
  ) async throws -> VerificationOutcome {
    do {
      return try await verifier.verify(
        destination: destination, against: copy, expectedChecksum: expectedChecksum,
        isCancelled: { [weak self] in self?.isCancelledNow ?? false }, progress: progress)
    } catch let error where VerificationService.isMismatch(error) {
      throw CopyMismatchError(keptAs: ClipExportService.setAsideUnverified(destination).lastPathComponent)
    }
  }

  func resetControlState() { controlState.withLock { $0 = (cancelled: false, paused: false) } }
}

struct CopyMismatchError: LocalizedError {
  let keptAs: String
  var errorDescription: String? {
    "The copy did not match the original and was set aside as \(keptAs)"
  }
}
