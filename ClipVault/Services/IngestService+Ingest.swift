import Foundation

extension IngestService {
  func ingest(
    name: String, shootName: String, source: URL, destination: URL, videos: [SourceVideo], bookmarks: (Data?, Data?),
    settings: AppSettings, cameraCardMetadata: IngestCameraCardMetadata,
    leftovers: LeftoverSummary? = nil, extraFiles: [ExtraFile] = [],
    progress: @escaping @MainActor (IngestProgress) -> Void
  ) async throws -> ClipVaultProject {
    // Refuse before anything is created: never write into the source folder.
    if SourceDestinationGuard.destinationIsInsideSource(source: source, destination: destination) {
      throw PathValidationError.destinationOnSource
    }
    let activity = CriticalWork.shared.begin("Copying camera media")
    defer { CriticalWork.shared.end(activity) }
    self.resetControlState()
    self.copyService.isCancelled = { [weak self] in self?.isCancelledNow ?? false }
    self.copyService.isPaused = { [weak self] in self?.isPausedNow ?? false }
    return try await self.security.withAccessAsync(to: source) {
      try await self.security.withAccessAsync(to: destination) {
        let safeName = try SafeFilename.validatedComponent(name, label: "Project name")
        let projectFolder = SafeFilename.uniqueURL(
          for: destination.appendingPathComponent(safeName, isDirectory: true))
        guard SafeFilename.isContained(projectFolder, in: destination) else {
          throw PathValidationError.escapesDestination
        }
        try FileManager.default.createDirectory(
          at: projectFolder, withIntermediateDirectories: true)
        let bm = try? SecurityScopedBookmarkManager().bookmark(for: projectFolder)
        var reservedDestinationPaths = Set<String>()
        var selectedClips: [Clip] = []
        selectedClips.reserveCapacity(videos.count)
        // A RAW file and the proxy recorded with it differ only in their
        // extension, so they share a number when files are renamed.
        var numbers: [String: Int] = [:]
        for video in videos {
          let recording = (video.relativePath as NSString).deletingPathExtension.lowercased()
          let number = numbers[recording] ?? numbers.count + 1
          numbers[recording] = number
          selectedClips.append(
            self.placeholderClip(
              for: video,
              source: source,
              projectFolder: projectFolder,
              projectName: safeName,
              shootName: shootName,
              sequence: number,
              rename: settings.renameFilesDuringIngest,
              preserveSourceStructure: settings.preserveSourceStructure,
              cameraCardMetadata: cameraCardMetadata,
              reservedDestinationPaths: &reservedDestinationPaths
            )
          )
        }
        var project = ClipVaultProject(
          name: safeName,
          sourceBookmarkData: bookmarks.0,
          destinationBookmarkData: bookmarks.1,
          projectFolderBookmarkData: bm,
          projectFolderPath: projectFolder.path,
          ingestIncomplete: true,
          ingestStatus: .inProgress,
          totalSelectedClips: videos.count,
          copiedClipCount: 0,
          verifiedClipCount: 0,
          failedClipCount: 0,
          pendingClipCount: videos.count,
          lastIngestDate: Date(),
          canResumeIngest: true,
          clips: selectedClips
        )
        project.ingestCameraCardMetadata = cameraCardMetadata.isEmpty ? nil : cameraCardMetadata
        project.leftovers = leftovers
        project.extraFiles = extraFiles
        try self.store.save(project)
        let total = videos.reduce(Int64(0)) { $0 + $1.size } + extraFiles.reduce(Int64(0)) { $0 + $1.size }
        let fileCount = videos.count + extraFiles.count
        var done: Int64 = 0
        let started = Date()
        for (idx, v) in videos.enumerated() {
          if self.isCancelledNow {
            project.ingestIncomplete = true
            project.ingestStatus = .canceled
            project.canResumeIngest = true
            self.refreshCounts(&project)
            try self.store.save(project)
            return project
          }
          await progress(
            IngestProgress(
              currentFilename: v.url.lastPathComponent, currentIndex: idx + 1,
              totalCount: fileCount, copiedBytes: done, totalBytes: total,
              bytesPerSecond: Double(done) / max(1, Date().timeIntervalSince(started)),
              message: self.isPausedNow ? "Paused" : "Copying"))
          var clip = project.clips[idx]
          let fileStart = done
          let destURL = URL(fileURLWithPath: clip.currentPath)
          try SafeFilename.assertContained(destURL, in: projectFolder)
          clip.copyStatus = .copying
          project.clips[idx] = clip
          self.refreshCounts(&project)
          try self.store.save(project)
          try FileManager.default.createDirectory(
            at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
          do {
            // A file continued from an earlier partial copy always gets a checksum.
            let resumedFromPartial = StreamingCopyService.hasPartial(for: destURL)
            let copy = try await self.copyService.copyFile(
              from: v.url, to: destURL,
              computeChecksum: resumedFromPartial || settings.verificationMode == .strong,
              alreadyCopiedBytes: done, totalBytes: total
            ) { copied in
              progress(
                IngestProgress(
                  currentFilename: v.url.lastPathComponent, currentIndex: idx + 1,
                  totalCount: fileCount, copiedBytes: copied, totalBytes: total,
                  bytesPerSecond: Double(copied) / max(1, Date().timeIntervalSince(started)),
                  message: self.isPausedNow ? "Paused" : "Copying",
                  fileCopiedBytes: copied - fileStart, fileTotalBytes: v.size))
            }
            clip.copyStatus = .copied
            clip.verificationStatus = .copied
            let outcome = try await self.verifyCopy(copy, at: destURL) { checked in
              progress(
                IngestProgress(
                  currentFilename: v.url.lastPathComponent, currentIndex: idx + 1,
                  totalCount: fileCount, copiedBytes: fileStart + v.size, totalBytes: total,
                  bytesPerSecond: Double(fileStart + v.size) / max(1, Date().timeIntervalSince(started)),
                  message: "Verifying", fileCopiedBytes: checked, fileTotalBytes: v.size))
            }
            clip.verificationStatus = .verified
            clip.ingestDate = Date()
            // Persist strong SHA256 only - fast mode never invents a checksum.
            if let checksum = outcome.checksum, !checksum.isEmpty {
              clip.checksum = checksum
            }
            // Record the verified primary before touching backups so a backup
            // problem can never obscure it.
            clip.refreshPrimaryRecord(
              destinationPath: projectFolder.path, method: VerificationMethod(outcome.mode))
            // Only cancellation propagates; backup problems come back as results.
            let backupResults = try await self.copyBackupsIfNeeded(
              primaryFile: destURL,
              projectFolder: projectFolder,
              relativePath: clip.relativePath,
              source: source,
              originalChecksum: outcome.checksum,
              settings: settings
            ) { update in
              // Backup progress is per file; keep the overall ingest position.
              var update = update
              update.currentIndex = idx + 1
              update.totalCount = fileCount
              update.copiedBytes = fileStart + v.size
              update.totalBytes = total
              progress(update)
            }
            for result in backupResults { clip.setDestinationRecord(result.record()) }
            if let warning = backupResults.combinedWarning {
              clip.errorMessage = "Primary verified. Backup warning: \(warning)"
            }
          } catch is CancellationError {
            clip.verificationStatus = .pending
            clip.errorMessage = "Ingest canceled safely. Resume to continue this copy."
            // A finished copy that was not verified yet is still our file, so
            // Resume checks it instead of treating it as someone else's.
            if clip.copyStatus != .copied { clip.copyStatus = .pending }
            clip.refreshPrimaryRecord(destinationPath: projectFolder.path)
            project.clips[idx] = clip
            project.ingestIncomplete = true
            project.ingestStatus = .canceled
            project.canResumeIngest = true
            self.refreshCounts(&project)
            try self.store.save(project)
            return project
          } catch {
            clip.copyStatus = .failed
            clip.verificationStatus = .failed
            clip.errorMessage = StorageRecovery.message(for: error, operation: .ingest)
            clip.refreshPrimaryRecord(destinationPath: projectFolder.path)
          }
          if clip.verificationStatus == .verified {
            await self.metadata.enrich(&clip)
            if settings.generateThumbnailsDuringIngest {
              clip.thumbnailStatus = .generating
              do {
                let result = try await self.thumbnails.generate(
                  for: clip,
                  mediaURL: destURL,
                  project: project,
                  quality: settings.thumbnailQuality
                )
                clip.thumbnailPath = result.relativePath
                clip.thumbnailStatus = .generated
                clip.thumbnailErrorMessage = nil
              } catch {
                clip.thumbnailStatus = .failed
                clip.thumbnailErrorMessage = error.localizedDescription
              }
            }
          }
          project.clips[idx] = clip
          done += v.size
          self.refreshCounts(&project)
          try self.store.save(project)
        }
        try await self.copyExtraFiles(
          project: &project, sourceRoot: source, projectFolder: projectFolder, settings: settings,
          offset: ProgressOffset(
            files: videos.count, bytes: done, totalFiles: fileCount, totalBytes: total),
          progress: progress)
        self.refreshCounts(&project)
        if self.isCancelledNow, !project.unverifiedExtraFiles.isEmpty {
          project.ingestIncomplete = true
          project.ingestStatus = .canceled
          project.canResumeIngest = true
          try self.store.save(project)
          return project
        }
        project.ingestStatus =
          project.failedClipCount > 0 || !project.unverifiedExtraFiles.isEmpty ? .incomplete : .complete
        project.ingestIncomplete = project.ingestStatus != .complete
        project.canResumeIngest = project.ingestStatus.canResume
        try self.store.save(project)
        await progress(
          IngestProgress(
            currentFilename: "", currentIndex: fileCount, totalCount: fileCount,
            copiedBytes: total, totalBytes: total,
            message: project.ingestStatus == .complete ? "Complete" : "Completed with issues"))
        return project
      }
    }
  }
}
