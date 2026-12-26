import Foundation

extension IngestService {
  func placeholderClip(
    for video: SourceVideo,
    source: URL,
    projectFolder: URL,
    projectName: String,
    shootName: String,
    sequence: Int,
    rename: Bool,
    preserveSourceStructure: Bool,
    cameraCardMetadata: IngestCameraCardMetadata,
    reservedDestinationPaths: inout Set<String>
  ) -> Clip {
    let outputFilename = outputFilename(for: video, projectName: projectName, sequence: sequence, rename: rename)
    let cleanShootName = SafeFilename.safeFolderName(shootName)
    let flatRelativePath = cleanShootName.isEmpty ? outputFilename : "\(cleanShootName)/\(outputFilename)"
    var rel = preserveSourceStructure && !rename ? video.relativePath : flatRelativePath
    if !SafeFilename.isContained(projectFolder.appendingPathComponent(rel), in: projectFolder) {
      rel = outputFilename
    }
    let destURL = SafeFilename.uniqueURL(
      for: projectFolder.appendingPathComponent(rel),
      reserving: &reservedDestinationPaths
    )
    var clip = Clip(
      originalSourcePath: video.url.path,
      originalFilename: video.url.lastPathComponent,
      currentPath: destURL.path,
      currentFilename: destURL.lastPathComponent,
      relativePath: destURL.path.replacingOccurrences(of: projectFolder.path + "/", with: ""),
      fileSize: video.size,
      createdAt: video.createdAt,
      modifiedAt: video.modifiedAt,
      ingestDate: nil,
      sonyCardFolderPath: video.sonyCardFolderPath,
      cardVolumeName: source.lastPathComponent
    )
    clip.sourcePath = video.url.path
    clip.sourceRelativePath = video.relativePath
    clip.expectedFileSize = video.size
    clip.destinationRelativePath = clip.relativePath
    clip.copyStatus = .pending
    clip.verificationStatus = .pending
    clip.cameraLabel = cameraCardMetadata.cameraLabel
    clip.camera = cameraCardMetadata.cameraNameModel
    clip.cameraOperator = cameraCardMetadata.operatorName
    clip.cardVolumeName = cameraCardMetadata.cardOrReelName.isEmpty ? clip.cardVolumeName : cameraCardMetadata.cardOrReelName
    clip.shootDay = cameraCardMetadata.shootDay
    return clip
  }

  func refreshCounts(_ project: inout ClipVaultProject) {
    // Buckets are mutually exclusive and exhaustive so copied + failed + pending
    // always equals the clip count shown in progress UI.
    func isFailed(_ clip: Clip) -> Bool {
      clip.copyStatus == .failed || clip.verificationStatus == .failed
    }
    func isCopied(_ clip: Clip) -> Bool {
      !isFailed(clip) && (clip.copyStatus == .copied || clip.verificationStatus == .verified)
    }
    project.totalSelectedClips = max(project.totalSelectedClips, project.clips.count)
    project.copiedClipCount = project.clips.filter(isCopied).count
    project.verifiedClipCount = project.clips.filter { $0.verificationStatus == .verified }.count
    project.failedClipCount = project.clips.filter(isFailed).count
    project.pendingClipCount = project.clips.filter { !isFailed($0) && !isCopied($0) }.count
    project.lastIngestDate = Date()
  }

  func outputFilename(for video: SourceVideo, projectName: String, sequence: Int, rename: Bool) -> String {
    guard rename else { return video.url.lastPathComponent }
    let date = video.createdAt ?? video.modifiedAt ?? Date()
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd"
    let safeProject = SafeFilename.safeFolderName(projectName)
    return "\(safeProject)-\(formatter.string(from: date))-\(String(format: "%04d", sequence)).\(video.url.pathExtension)"
  }

  /// Backup destinations the current settings ask for.
  static func configuredBackupRoles(for settings: AppSettings) -> Set<DestinationRole> {
    configuredBackupRoles(mode: settings.backupTransferMode)
  }

  static func configuredBackupRoles(mode: String) -> Set<DestinationRole> {
    switch mode {
    case "Primary + Backup 1": return [.backup1]
    case "Primary + Backup 1 + Backup 2": return [.backup1, .backup2]
    default: return []
    }
  }

  /// Copies the verified primary to the configured backups. `roles` limits the
  /// work to specific destinations (used by resume so a verified backup is never
  /// re-copied); `nil` means every configured backup. `originalChecksum` is the
  /// checksum taken from the card, so a backup is proven against the original
  /// without reading the card again.
  func copyBackupsIfNeeded(
    primaryFile: URL,
    projectFolder: URL,
    relativePath: String,
    source: URL?,
    originalChecksum: String?,
    settings: AppSettings,
    roles: Set<DestinationRole>? = nil,
    progress: @escaping @MainActor (IngestProgress) -> Void
  ) async throws -> [BackupCopyResult] {
    typealias BackupConfiguration = (path: String, bookmark: String, persistKey: String)
    let backups: [BackupConfiguration]
    switch settings.backupTransferMode {
    case "Primary + Backup 1":
      backups = [(
        settings.backupDestination1Path,
        settings.backupDestination1BookmarkBase64,
        StoragePreferences.backup1BookmarkKey
      )]
    case "Primary + Backup 1 + Backup 2":
      backups = [
        (
          settings.backupDestination1Path,
          settings.backupDestination1BookmarkBase64,
          StoragePreferences.backup1BookmarkKey
        ),
        (
          settings.backupDestination2Path,
          settings.backupDestination2BookmarkBase64,
          StoragePreferences.backup2BookmarkKey
        ),
      ]
    default:
      backups = []
    }

    var results: [BackupCopyResult] = []
    for (index, backup) in backups.enumerated() {
      let role: DestinationRole = index == 0 ? .backup1 : .backup2
      if let roles, !roles.contains(role) { continue }
      let label = role.label
      guard !backup.path.isEmpty else {
        results.append(BackupCopyResult(role: role, rootPath: "", warning: "\(label) is not configured."))
        continue
      }
      guard let root = StoragePreferences.backupURL(
        path: backup.path,
        bookmarkBase64: backup.bookmark,
        persistKey: backup.persistKey
      ), FileManager.default.fileExists(atPath: root.path) else {
        results.append(BackupCopyResult(
          role: role, rootPath: backup.path,
          warning: "\(label) is unavailable. The primary copy remains verified."))
        continue
      }

      // The card is read-only to us, so a backup must never land on it either.
      if let source,
        SourceDestinationGuard.conflict(
          source: source,
          destination: root,
          sourceLooksLikeCard: SourceScanner().detectCardType(source: source) != .generic
        ) != nil {
        results.append(BackupCopyResult(
          role: role, rootPath: root.path,
          warning: "\(label) is on the source card. Choose a folder on a different drive."))
        continue
      }
      let backupFolder = root.appendingPathComponent(projectFolder.lastPathComponent, isDirectory: true)
      if SafeFilename.isContained(backupFolder, in: projectFolder) {
        results.append(BackupCopyResult(
          role: role, rootPath: root.path,
          warning: "\(label) is the same folder as the primary destination. Choose a different folder."))
        continue
      }

      do {
        let destination = SafeFilename.uniqueURL(
          for: root
            .appendingPathComponent(projectFolder.lastPathComponent, isDirectory: true)
            .appendingPathComponent(relativePath)
        )
        try SafeFilename.assertContained(destination, in: root)
        try FileManager.default.createDirectory(
          at: destination.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        let size = Int64((try? primaryFile.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        await progress(IngestProgress(
          currentFilename: primaryFile.lastPathComponent,
          copiedBytes: 0,
          totalBytes: size,
          message: "Copying \(label)",
          fileTotalBytes: size
        ))
        let resumedFromPartial = StreamingCopyService.hasPartial(for: destination)
        let copy = try await self.copyService.copyFile(
          from: primaryFile,
          to: destination,
          computeChecksum: resumedFromPartial || settings.verificationMode == .strong,
          alreadyCopiedBytes: 0,
          totalBytes: size
        ) { copied in
          progress(IngestProgress(
            currentFilename: primaryFile.lastPathComponent,
            copiedBytes: copied,
            totalBytes: size,
            message: "Copying \(label)",
            fileCopiedBytes: copied,
            fileTotalBytes: size
          ))
        }
        let outcome = try await self.verifyCopy(
          copy, at: destination, expectedChecksum: originalChecksum
        ) { checked in
          progress(IngestProgress(
            currentFilename: primaryFile.lastPathComponent,
            copiedBytes: size,
            totalBytes: size,
            message: "Verifying \(label)",
            fileCopiedBytes: checked,
            fileTotalBytes: size
          ))
        }
        results.append(BackupCopyResult(role: role, rootPath: root.path, byteSize: size, outcome: outcome))
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        results.append(BackupCopyResult(
          role: role, rootPath: root.path,
          warning: StorageRecovery.message(for: error, operation: .backup)))
      }
    }
    return results
  }
}

extension IngestService {
  /// Copies only the backups that are missing or failed for clips whose primary
  /// is verified, updating just those destinations' records. Verified
  /// destinations are never re-copied. Returns early (leaving remaining clips
  /// untouched) if the user cancels.
  func retryIncompleteBackups(
    project: inout ClipVaultProject,
    projectFolder: URL,
    settings: AppSettings,
    checkpoint: Checkpoint? = nil,
    progress: @escaping @MainActor (IngestProgress) -> Void
  ) async throws {
    let configured = Self.configuredBackupRoles(for: settings)
    guard !configured.isEmpty else { return }
    let warningPrefix = "Primary verified. Backup warning:"

    for index in project.clips.indices {
      if isCancelledNow { return }
      var clip = project.clips[index]
      guard clip.verificationStatus == .verified else { continue }
      let missing = configured.filter { clip.destinationRecord(for: $0)?.isVerified != true }
      guard !missing.isEmpty else { continue }
      let primaryFile = URL(fileURLWithPath: clip.currentPath)
      guard FileManager.default.fileExists(atPath: primaryFile.path) else { continue }

      let results: [BackupCopyResult]
      do {
        results = try await copyBackupsIfNeeded(
          primaryFile: primaryFile,
          projectFolder: projectFolder,
          // Backups keep the layout of the original ingest, even when the
          // clip was moved in the library afterwards.
          relativePath: clip.destinationRelativePath.isEmpty ? clip.relativePath : clip.destinationRelativePath,
          source: clip.sourceRootURL,
          originalChecksum: clip.checksum,
          settings: settings,
          roles: missing,
          progress: progress
        )
      } catch is CancellationError {
        return
      }
      for result in results { clip.setDestinationRecord(result.record()) }
      if let warning = results.combinedWarning {
        clip.errorMessage = "\(warningPrefix) \(warning)"
      } else if clip.errorMessage?.hasPrefix(warningPrefix) == true {
        // Every requested backup is verified now; drop the stale warning.
        clip.errorMessage = nil
      }
      project.clips[index] = clip
      try await persist(project, checkpoint)
    }
  }

  /// Retries incomplete backups on their own, without touching primary copies,
  /// so a finished project with a backup warning can be repaired.
  func retryBackups(
    project: ClipVaultProject,
    settings: AppSettings,
    checkpoint: Checkpoint? = nil,
    progress: @escaping @MainActor (IngestProgress) -> Void
  ) async throws -> ClipVaultProject {
    let activity = CriticalWork.shared.begin("Copying backups")
    defer { CriticalWork.shared.end(activity) }
    resetControlState()
    copyService.isCancelled = { [weak self] in self?.isCancelledNow ?? false }
    copyService.isPaused = { [weak self] in self?.isPausedNow ?? false }
    let projectFolder = security.projectFolderURL(for: project)
    return try await security.withAccessAsync(to: projectFolder) {
      var updated = project
      try await self.retryIncompleteBackups(
        project: &updated, projectFolder: projectFolder, settings: settings,
        checkpoint: checkpoint, progress: progress)
      // Only used to refuse a backup folder on the source card.
      let sourceRoot = updated.clips.first?.sourceRootURL
        ?? updated.sourceBookmarkData.flatMap { try? self.security.resolve($0, mountIfNeeded: false) }
      try await self.copyExtraFiles(
        project: &updated, sourceRoot: sourceRoot, projectFolder: projectFolder, settings: settings,
        backupsOnly: true, checkpoint: checkpoint, progress: progress)
      try await self.persist(updated, checkpoint)
      return updated
    }
  }
}

/// Outcome of copying one clip to one backup destination. `warning` is set when
/// the backup did not complete; the primary copy is unaffected either way.
struct BackupCopyResult {
  var role: DestinationRole
  var rootPath: String
  var byteSize: Int64 = 0
  var outcome: VerificationOutcome?
  var warning: String?

  /// Per-destination record for this result. Never labels a size check as
  /// checksum verification.
  func record(now: Date = Date()) -> DestinationCopyRecord {
    var record = DestinationCopyRecord(role: role)
    record.destinationPath = rootPath
    record.byteSize = byteSize
    record.updatedAt = now
    if let outcome, warning == nil {
      record.copyState = .copied
      record.verificationState = .verified
      record.checksum = outcome.checksum
      record.verificationMethod = outcome.checksum == nil ? .sizeCheck : .sha256
    } else {
      record.copyState = .failed
      record.verificationState = .failed
      record.errorMessage = warning
    }
    return record
  }
}

extension Array where Element == BackupCopyResult {
  /// Joined backup warnings in the wording ingest has always stored, or nil.
  var combinedWarning: String? {
    let warnings = compactMap(\.warning)
    return warnings.isEmpty ? nil : warnings.joined(separator: " ")
  }
}

// MARK: - Photos, audio and other files

extension IngestService {
  /// Position of the other files within a larger ingest, for progress only.
  struct ProgressOffset {
    var files: Int
    var bytes: Int64
    var totalFiles: Int
    var totalBytes: Int64
  }

  /// Copies and verifies the project's other files, then any missing backups of
  /// them. Finished files are skipped, so this also serves resume. With
  /// `backupsOnly` the source is never read. Returns early if the user cancels.
  func copyExtraFiles(
    project: inout ClipVaultProject,
    sourceRoot: URL?,
    projectFolder: URL,
    settings: AppSettings,
    backupsOnly: Bool = false,
    offset: ProgressOffset? = nil,
    checkpoint: Checkpoint? = nil,
    progress: @escaping @MainActor (IngestProgress) -> Void
  ) async throws {
    let configured = Self.configuredBackupRoles(for: settings)
    let work = project.extraFiles.indices.filter { index in
      let file = project.extraFiles[index]
      return file.isVerified
        ? configured.contains { file.record(for: $0)?.isVerified != true }
        : !backupsOnly
    }
    guard !work.isEmpty else { return }
    let start = offset ?? ProgressOffset(
      files: 0, bytes: 0, totalFiles: work.count,
      totalBytes: work.reduce(Int64(0)) { $0 + project.extraFiles[$1].size })
    var reserved = Set(
      (project.clips.map { URL(fileURLWithPath: $0.currentPath) }
        + project.extraFiles.map { projectFolder.appendingPathComponent($0.relativePath) })
        .map(\.standardizedFileURL.path))
    var done = start.bytes
    // A card can hold thousands of photos, so the project is not rewritten for
    // every one. Resume verifies any finished file that was not recorded yet.
    var lastSave = Date()

    for (position, index) in work.enumerated() {
      if isCancelledNow { break }
      var file = project.extraFiles[index]
      let fileStart = done
      let name = (file.relativePath as NSString).lastPathComponent
      let size = file.size
      let report: @MainActor (String, Int64) -> Void = { message, bytes in
        progress(IngestProgress(
          currentFilename: name,
          currentIndex: start.files + position + 1, totalCount: start.totalFiles,
          copiedBytes: fileStart + min(bytes, size), totalBytes: start.totalBytes,
          message: message, fileCopiedBytes: bytes, fileTotalBytes: size))
      }

      if !file.isVerified {
        await copyExtraPrimary(
          &file, sourceRoot: sourceRoot, projectFolder: projectFolder, settings: settings,
          reserved: &reserved, report: report)
      }
      if file.isVerified, !isCancelledNow {
        let missing = configured.filter { file.record(for: $0)?.isVerified != true }
        if !missing.isEmpty,
          let results = try? await copyBackupsIfNeeded(
            primaryFile: projectFolder.appendingPathComponent(file.relativePath),
            projectFolder: projectFolder,
            relativePath: file.relativePath,
            source: sourceRoot,
            originalChecksum: file.record(for: .primary)?.checksum,
            settings: settings,
            roles: missing,
            progress: { report($0.message, $0.fileCopiedBytes) }
          ) {
          for result in results { file.setRecord(result.record()) }
        }
      }
      project.extraFiles[index] = file
      done += size
      if Date().timeIntervalSince(lastSave) > 2 {
        try await persist(project, checkpoint)
        lastSave = Date()
      }
    }
    try await persist(project, checkpoint)
  }

  private func copyExtraPrimary(
    _ file: inout ExtraFile,
    sourceRoot: URL?,
    projectFolder: URL,
    settings: AppSettings,
    reserved: inout Set<String>,
    report: @escaping @MainActor (String, Int64) -> Void
  ) async {
    let previousState = file.record(for: .primary)?.copyState ?? .pending
    var destination = projectFolder.appendingPathComponent(file.relativePath)
    var record = DestinationCopyRecord(role: .primary)
    record.destinationPath = projectFolder.path
    record.byteSize = file.size
    do {
      guard let sourceRoot, case let source = sourceRoot.appendingPathComponent(file.sourceRelativePath),
        FileManager.default.fileExists(atPath: source.path)
      else { throw CocoaError(.fileReadNoSuchFile) }
      try SafeFilename.assertContained(source, in: sourceRoot)
      try SafeFilename.assertContained(destination, in: projectFolder)
      try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

      var outcome: VerificationOutcome?
      if FileManager.default.fileExists(atPath: destination.path) {
        do {
          outcome = try await verifier.verify(source: source, destination: destination, mode: .strong)
        } catch let error where VerificationService.isMismatch(error) {
          if previousState == .pending {
            // Not known to be ours: leave it alone and use a free name.
            destination = SafeFilename.uniqueURL(for: destination, reserving: &reserved)
            let folder = (file.relativePath as NSString).deletingLastPathComponent as NSString
            file.relativePath = folder.appendingPathComponent(destination.lastPathComponent)
          } else {
            let keptAs = ClipExportService.setAsideUnverified(destination).lastPathComponent
            if FileManager.default.fileExists(atPath: destination.path) {
              throw CopyMismatchError(keptAs: keptAs)
            }
          }
        }
      }
      let verified: VerificationOutcome
      if let outcome {
        verified = outcome
      } else {
        let copy = try await copyService.copyFile(
          from: source, to: destination,
          computeChecksum: StreamingCopyService.hasPartial(for: destination)
            || settings.verificationMode == .strong,
          alreadyCopiedBytes: 0, totalBytes: file.size
        ) { report("Copying other files", $0) }
        record.copyState = .copied
        verified = try await verifyCopy(copy, at: destination) { report("Verifying other files", $0) }
      }
      record.copyState = .copied
      record.verificationState = .verified
      record.verificationMethod = VerificationMethod(verified.mode)
      record.checksum = verified.checksum
    } catch is CancellationError {
      record.verificationState = .pending
    } catch {
      record.copyState = .failed
      record.verificationState = .failed
      record.errorMessage = StorageRecovery.message(for: error, operation: .ingest)
    }
    record.updatedAt = Date()
    file.setRecord(record)
  }
}
