import AppKit
import Foundation

extension LibraryViewModel {
  func addFolder(_ name: String) {
    let folder = SafeFilename.safeFolderName(name)
    if !folder.isEmpty && !project.customFolders.contains(folder) {
      project.customFolders.append(folder)
      save()
    }
  }

  func renameFolder(_ folder: String, to newName: String) {
    let clean = SafeFilename.safeFolderName(newName)
    guard !clean.isEmpty, let index = project.customFolders.firstIndex(of: folder) else { return }
    project.customFolders[index] = clean
    for i in project.clips.indices where project.clips[i].assignedFolder == folder {
      project.clips[i].assignedFolder = clean
    }
    save()
  }

  func deleteFolder(_ folder: String) {
    project.customFolders.removeAll { $0 == folder }
    for i in project.clips.indices where project.clips[i].assignedFolder == folder {
      project.clips[i].assignedFolder = nil
    }
    save()
  }

  /// Moving files while they are being copied or backed up would pull them out
  /// from under the copy.
  private func refuseMoveWhileCopying() -> Bool {
    guard isCopying else { return false }
    operationError = "Wait for the copy to finish, or stop it, before moving clips."
    canRetryProjectSave = false
    return true
  }

  func moveSelected(to folder: String) {
    guard !refuseMoveWhileCopying() else { return }
    var continuingBatch = false
    for id in activeSelectionIDs {
      guard let i = project.clips.firstIndex(where: { $0.id == id }) else { continue }
      do {
        try mover.move(
          clip: &project.clips[i], to: folder, projectFolder: security.projectFolderURL(for: project),
          continuingBatch: continuingBatch)
        continuingBatch = true
      } catch {
        project.clips[i].errorMessage = error.localizedDescription
      }
    }
    save()
  }

  func undoMove() {
    guard !refuseMoveWhileCopying() else { return }
    do {
      try mover.undo(project: &project)
      save()
    } catch {
      save()
      operationError = "The last move could not be undone: \(error.localizedDescription)"
      canRetryProjectSave = false
    }
  }

  func reveal() {
    let urls = activeSelectionIDs.compactMap { id -> URL? in
      guard let clip = project.clips.first(where: { $0.id == id }) else { return nil }
      return resolvedMediaURL(for: clip)
    }
    NSWorkspace.shared.activateFileViewerSelecting(urls.isEmpty ? [security.projectFolderURL(for: project)] : urls)
  }

  /// Merges copy progress into the open project and saves the result, so edits
  /// made during the copy survive both in memory and on disk.
  func applyIngestCheckpoint(_ snapshot: ClipVaultProject) throws {
    project.adoptIngestProgress(from: snapshot, since: ingestCheckpointBase ?? snapshot)
    ingestCheckpointBase = snapshot
    try store.save(project)
  }

  func stopCopying() { ingestService.cancel() }

  private func finishCopying() {
    ingestCheckpointBase = nil
    copyProgress = nil
  }

  func resumeIngest() {
    guard !isCopying else { return }
    Task {
      isResumingIngest = true
      operationError = nil
      canRetryProjectSave = false
      ingestCheckpointBase = project
      defer {
        isResumingIngest = false
        finishCopying()
      }
      do {
        _ = try await ingestService.resume(
          project: project,
          settings: AppSettings(),
          checkpoint: { try self.applyIngestCheckpoint($0) }
        ) { self.copyProgress = $0 }
        if project.failedClipCount > 0 {
          operationError = "Resume finished with \(project.failedClipCount) clip\(project.failedClipCount == 1 ? "" : "s") still needing attention. Reconnect missing storage, then retry the ingest."
        } else if let failed = project.unverifiedExtraFiles.first {
          let reason = failed.record(for: .primary)?.errorMessage ?? "Resume the ingest to continue."
          operationError = "\(project.unverifiedExtraFiles.count) photos, audio or other files are not copied yet. \(reason)"
        }
      } catch {
        let message = StorageRecovery.message(for: error, operation: .resumeIngest)
        for index in project.clips.indices where project.clips[index].verificationStatus != .verified {
          project.clips[index].errorMessage = message
        }
        project.ingestStatus = .incomplete
        project.ingestIncomplete = true
        project.canResumeIngest = true
        save()
        if !canRetryProjectSave {
          operationError = message
          canRetryProjectSave = false
        }
      }
    }
  }

  /// Clips and other files whose primary is verified but that still lack a verified copy on a
  /// configured backup destination.
  var backupsNeedingRetry: Int {
    let mode = UserDefaults.standard.string(forKey: "backupTransferMode") ?? "Primary only"
    let roles = IngestService.configuredBackupRoles(mode: mode)
    return project.clipsMissingBackups(configured: roles) + project.extraFilesMissingBackups(configured: roles)
  }

  func retryBackups() {
    guard !isCopying else { return }
    Task {
      isRetryingBackups = true
      operationError = nil
      canRetryProjectSave = false
      ingestCheckpointBase = project
      defer {
        isRetryingBackups = false
        finishCopying()
      }
      do {
        _ = try await ingestService.retryBackups(
          project: project,
          settings: AppSettings(),
          checkpoint: { try self.applyIngestCheckpoint($0) }
        ) { self.copyProgress = $0 }
        let remaining = backupsNeedingRetry
        if remaining > 0 {
          operationError = "\(remaining) file\(remaining == 1 ? "" : "s") still need a backup copy. Reconnect the backup destination, then try again."
        }
      } catch {
        operationError = StorageRecovery.message(for: error, operation: .backup)
      }
    }
  }

  /// Reminder that the source held files this ingest did not copy.
  var leftoverWarning: String? {
    guard let leftovers = project.leftovers, !leftovers.isAcknowledged else { return nil }
    return leftovers.message
  }

  func acknowledgeLeftovers() {
    project.leftovers?.isAcknowledged = true
    save()
  }

  func revealProject() {
    NSWorkspace.shared.activateFileViewerSelecting([security.projectFolderURL(for: project)])
  }

  func copySelectedFilenames() {
    let names = activeSelectionIDs.compactMap { id in project.clips.first { $0.id == id }?.currentFilename }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
  }

}
