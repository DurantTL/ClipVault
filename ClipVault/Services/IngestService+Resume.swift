import Foundation

extension IngestService {
  /// Continues an incomplete project using the same streamed-copy and verification
  /// guarantees as a new ingest. Existing completed destination files are verified
  /// before their project records are marked verified.
  func resume(
    project: ClipVaultProject,
    settings: AppSettings,
    checkpoint: Checkpoint? = nil,
    progress: @escaping @MainActor (IngestProgress) -> Void
  ) async throws -> ClipVaultProject {
    guard let sourceBookmark = project.sourceBookmarkData else {
      throw NSError(
        domain: "ClipVault",
        code: 21,
        userInfo: [NSLocalizedDescriptionKey: "Source access is unavailable. Reconnect the source card and open it with New Ingest before resuming."]
      )
    }

    return try await resume(
      project: project, sourceRoot: try security.resolve(sourceBookmark), settings: settings,
      checkpoint: checkpoint, progress: progress)
  }

  func resume(
    project: ClipVaultProject,
    sourceRoot: URL,
    settings: AppSettings,
    checkpoint: Checkpoint? = nil,
    progress: @escaping @MainActor (IngestProgress) -> Void
  ) async throws -> ClipVaultProject {
    let activity = CriticalWork.shared.begin("Resuming an ingest")
    defer { CriticalWork.shared.end(activity) }
    self.resetControlState()
    self.copyService.isCancelled = { [weak self] in self?.isCancelledNow ?? false }
    self.copyService.isPaused = { [weak self] in self?.isPausedNow ?? false }

    let projectFolder = security.projectFolderURL(for: project)
    return try await security.withAccessAsync(to: sourceRoot) {
      try await self.security.withAccessAsync(to: projectFolder) {
        var resumed = project
        resumed.ingestStatus = .inProgress
        resumed.canResumeIngest = true
        try await self.persist(resumed, checkpoint)

        let unfinished = resumed.clips.indices.filter {
          resumed.clips[$0].verificationStatus != .verified
        }
        let totalBytes = unfinished.reduce(Int64(0)) {
          $0 + resumed.clips[$1].expectedFileSize
        }
        var completedBytes: Int64 = 0

        for (position, index) in unfinished.enumerated() {
          if self.isCancelledNow { break }
          var clip = resumed.clips[index]
          let source: URL
          if !clip.sourceRelativePath.isEmpty {
            source = sourceRoot.appendingPathComponent(clip.sourceRelativePath)
          } else {
            source = URL(fileURLWithPath: clip.sourcePath.isEmpty ? clip.originalSourcePath : clip.sourcePath)
          }
          var destination = URL(fileURLWithPath: clip.currentPath)
          let previousCopyStatus = clip.copyStatus
          guard FileManager.default.fileExists(atPath: source.path) else {
            clip.copyStatus = .failed
            clip.verificationStatus = .failed
            clip.errorMessage = "Source is not connected. Reconnect the source card and try again."
            resumed.clips[index] = clip
            self.refreshCounts(&resumed)
            try await self.persist(resumed, checkpoint)
            continue
          }

          do {
            try SafeFilename.assertContained(destination, in: projectFolder)
            if !clip.sourceRelativePath.isEmpty { try SafeFilename.assertContained(source, in: sourceRoot) }
            try FileManager.default.createDirectory(
              at: destination.deletingLastPathComponent(),
              withIntermediateDirectories: true
            )
            clip.copyStatus = .copying
            clip.verificationStatus = .pending
            resumed.clips[index] = clip
            try await self.persist(resumed, checkpoint)

            var existingOutcome: VerificationOutcome?
            if FileManager.default.fileExists(atPath: destination.path) {
              do {
                existingOutcome = try await self.verifier.verify(
                  source: source, destination: destination, mode: .strong)
              } catch let error where VerificationService.isMismatch(error) {
                if previousCopyStatus == .pending {
                  // We never finished writing this clip, so the file may belong
                  // to someone else. Leave it alone and copy to a free name.
                  var reserved = Set(resumed.clips.map {
                    URL(fileURLWithPath: $0.currentPath).standardizedFileURL.path
                  })
                  destination = SafeFilename.uniqueURL(for: destination, reserving: &reserved)
                  let folder = (clip.relativePath as NSString).deletingLastPathComponent as NSString
                  clip.currentPath = destination.path
                  clip.currentFilename = destination.lastPathComponent
                  clip.relativePath = folder.appendingPathComponent(destination.lastPathComponent)
                  clip.destinationRelativePath = clip.relativePath
                } else {
                  let keptAs = ClipExportService.setAsideUnverified(destination).lastPathComponent
                  if FileManager.default.fileExists(atPath: destination.path) {
                    throw CopyMismatchError(keptAs: keptAs)
                  }
                }
              }
            }
            let outcome: VerificationOutcome
            if let existingOutcome {
              outcome = existingOutcome
            } else {
              let fileStart = completedBytes
              let fileSize = clip.expectedFileSize
              let filename = clip.currentFilename
              let copy = try await self.copyService.copyFile(
                from: source,
                to: destination,
                computeChecksum: true,
                alreadyCopiedBytes: completedBytes,
                totalBytes: totalBytes
              ) { copied in
                progress(IngestProgress(
                  currentFilename: filename,
                  currentIndex: position + 1,
                  totalCount: unfinished.count,
                  copiedBytes: copied,
                  totalBytes: totalBytes,
                  message: "Resuming copy",
                  fileCopiedBytes: copied - fileStart,
                  fileTotalBytes: fileSize
                ))
              }
              clip.copyStatus = .copied
              outcome = try await self.verifyCopy(copy, at: destination) { checked in
                progress(IngestProgress(
                  currentFilename: filename,
                  currentIndex: position + 1,
                  totalCount: unfinished.count,
                  copiedBytes: fileStart + fileSize,
                  totalBytes: totalBytes,
                  message: "Verifying",
                  fileCopiedBytes: checked,
                  fileTotalBytes: fileSize
                ))
              }
            }
            clip.copyStatus = .copied
            clip.verificationStatus = .verified
            if let checksum = outcome.checksum, !checksum.isEmpty {
              clip.checksum = checksum
            }
            clip.errorMessage = nil
            clip.ingestDate = Date()
            clip.refreshPrimaryRecord(destinationPath: projectFolder.path, method: VerificationMethod(outcome.mode))
            await self.metadata.enrich(&clip)
          } catch is CancellationError {
            if clip.copyStatus != .copied { clip.copyStatus = .pending }
            clip.verificationStatus = .pending
            clip.errorMessage = "Ingest canceled safely. Resume to continue this copy."
            clip.refreshPrimaryRecord(destinationPath: projectFolder.path)
            resumed.ingestStatus = .canceled
            resumed.ingestIncomplete = true
            resumed.canResumeIngest = true
          } catch {
            clip.copyStatus = .failed
            clip.verificationStatus = .failed
            clip.errorMessage = StorageRecovery.message(for: error, operation: .resumeIngest)
            clip.refreshPrimaryRecord(destinationPath: projectFolder.path)
          }
          resumed.clips[index] = clip
          completedBytes += clip.expectedFileSize
          self.refreshCounts(&resumed)
          try await self.persist(resumed, checkpoint)
          if resumed.ingestStatus == .canceled { break }
        }

        if resumed.ingestStatus != .canceled, !self.isCancelledNow {
          try await self.copyExtraFiles(
            project: &resumed, sourceRoot: sourceRoot, projectFolder: projectFolder, settings: settings,
            checkpoint: checkpoint, progress: progress)
        }

        // Primary copies are settled; now copy only the backups that are still
        // missing or failed (verified destinations are left alone).
        if resumed.ingestStatus != .canceled, !self.isCancelledNow {
          try await self.retryIncompleteBackups(
            project: &resumed, projectFolder: projectFolder, settings: settings,
            checkpoint: checkpoint, progress: progress)
        }

        let wasCanceled = resumed.ingestStatus == .canceled || self.isCancelledNow
        self.refreshCounts(&resumed)
        if wasCanceled {
          resumed.ingestStatus = .canceled
          resumed.ingestIncomplete = true
          resumed.canResumeIngest = true
        } else {
          resumed.ingestStatus = resumed.pendingClipCount == 0 && resumed.failedClipCount == 0
            && resumed.unverifiedExtraFiles.isEmpty
            ? .complete
            : .incomplete
          resumed.ingestIncomplete = resumed.ingestStatus != .complete
          resumed.canResumeIngest = resumed.ingestStatus.canResume
        }
        try await self.persist(resumed, checkpoint)
        return resumed
      }
    }
  }
}
