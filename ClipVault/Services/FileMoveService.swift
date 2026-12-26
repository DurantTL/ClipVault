import Foundation

struct MoveRecord {
  let clipID: UUID
  let from: URL
  let to: URL
  let oldFolder: String?
}
final class FileMoveService {
  /// Every move from the last user action, so Undo restores the whole batch.
  private(set) var lastBatch: [MoveRecord] = []
  var lastMove: MoveRecord? { lastBatch.last }
  private let security = SecurityScopedBookmarkManager()
  func move(clip: inout Clip, to folder: String, projectFolder: URL, continuingBatch: Bool = false) throws {
    try security.withAccess(to: projectFolder) {
      let targetDir = projectFolder.appendingPathComponent(
        SafeFilename.safeFolderName(folder), isDirectory: true)
      try SafeFilename.assertContained(targetDir, in: projectFolder)
      try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
      let from = URL(fileURLWithPath: clip.currentPath)
      // A project file can name any path. Only the project's own copies are
      // ever moved, never a card or someone else's file.
      try SafeFilename.assertContained(from, in: projectFolder)
      let to = SafeFilename.uniqueURL(for: targetDir.appendingPathComponent(clip.currentFilename))
      try FileManager.default.moveItem(at: from, to: to)
      if !continuingBatch { lastBatch = [] }
      lastBatch.append(MoveRecord(clipID: clip.id, from: from, to: to, oldFolder: clip.assignedFolder))
      clip.currentPath = to.path
      clip.currentFilename = to.lastPathComponent
      clip.assignedFolder = folder
      clip.relativePath = Self.relativePath(of: to, in: projectFolder)
    }
  }
  private static func relativePath(of url: URL, in folder: URL) -> String {
    url.path.hasPrefix(folder.path + "/") ? String(url.path.dropFirst(folder.path.count + 1)) : url.lastPathComponent
  }
  func undo(project: inout ClipVaultProject) throws {
    let projectFolder = security.projectFolderURL(for: project)
    try security.withAccess(to: projectFolder) {
      // Records are dropped one at a time, so a failure part way through can be
      // retried for the clips that are still moved.
      while let m = lastBatch.last {
        if let i = project.clips.firstIndex(where: { $0.id == m.clipID }) {
          let dest = SafeFilename.uniqueURL(for: m.from)
          try FileManager.default.moveItem(at: m.to, to: dest)
          project.clips[i].currentPath = dest.path
          project.clips[i].currentFilename = dest.lastPathComponent
          project.clips[i].assignedFolder = m.oldFolder
          project.clips[i].relativePath = Self.relativePath(of: dest, in: projectFolder)
        }
        lastBatch.removeLast()
      }
    }
  }
}
