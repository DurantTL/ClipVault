import XCTest

@testable import SlateBox

@MainActor
final class LibraryViewModelTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("clipvault-library-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    UserDefaults.standard.set(false, forKey: "autoAdvanceAfterRating")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func makeClip(_ name: String, copied: Bool = true) -> Clip {
    var clip = Clip(
      originalSourcePath: "/Volumes/CARD/\(name)",
      originalFilename: name,
      currentPath: folder.appendingPathComponent(name).path,
      currentFilename: name,
      relativePath: name,
      fileSize: 1024
    )
    clip.copyStatus = copied ? .copied : .pending
    clip.verificationStatus = copied ? .verified : .pending
    return clip
  }

  private func makeViewModel(_ clips: [Clip]) -> LibraryViewModel {
    let project = ClipVaultProject(name: "Test", projectFolderPath: folder.path, clips: clips)
    return LibraryViewModel(project: project)
  }

  // MARK: - Rating / cull status sync

  func testSetRatingKeepsCullStatusInSync() {
    let clip = makeClip("A.mp4")
    let vm = makeViewModel([clip])
    vm.selectedClipID = clip.id
    vm.selectedClipIDs = [clip.id]

    let expectations: [(Int, CullStatus)] = [(1, .reject), (3, .maybe), (5, .keep), (0, .unrated)]
    for (rating, status) in expectations {
      vm.setRating(rating)
      XCTAssertEqual(vm.selectedClip?.rating, rating)
      XCTAssertEqual(vm.selectedClip?.cullStatus, status)
    }
  }

  func testSetStatusAppliesToWholeMultiSelection() {
    let a = makeClip("A.mp4")
    let b = makeClip("B.mp4")
    let c = makeClip("C.mp4")
    let vm = makeViewModel([a, b, c])
    vm.selectedClipID = a.id
    vm.selectedClipIDs = [a.id, b.id]

    vm.setStatus(.keep)

    XCTAssertEqual(vm.project.clips.first { $0.id == a.id }?.cullStatus, .keep)
    XCTAssertEqual(vm.project.clips.first { $0.id == b.id }?.cullStatus, .keep)
    XCTAssertEqual(vm.project.clips.first { $0.id == c.id }?.cullStatus, .unrated)
  }

  func testRatingChangesArePersistedToProjectFile() throws {
    let clip = makeClip("A.mp4")
    let vm = makeViewModel([clip])
    vm.selectedClipID = clip.id
    vm.selectedClipIDs = [clip.id]
    vm.setRating(4)

    let reloaded = try ProjectStore().load(from: folder)
    XCTAssertEqual(reloaded.clips.first?.rating, 4)
    XCTAssertEqual(reloaded.clips.first?.cullStatus, .keep)
  }

  // MARK: - Filters

  func testStatusAndStarFilters() {
    var keep = makeClip("K.mp4"); keep.applyRating(5)
    var maybe = makeClip("M.mp4"); maybe.applyRating(3)
    var reject = makeClip("R.mp4"); reject.applyRating(1)
    let unrated = makeClip("U.mp4")
    let vm = makeViewModel([keep, maybe, reject, unrated])

    func names(_ filter: String) -> Set<String> {
      vm.filter = filter
      return Set(vm.filteredClips.map(\.currentFilename))
    }

    XCTAssertEqual(names("All Clips").count, 4)
    XCTAssertEqual(names("Keep"), ["K.mp4"])
    XCTAssertEqual(names("Maybe"), ["M.mp4"])
    XCTAssertEqual(names("Reject"), ["R.mp4"])
    XCTAssertEqual(names("Unrated"), ["U.mp4"])
    XCTAssertEqual(names("4+ Stars"), ["K.mp4"])
    XCTAssertEqual(names("Favorites (5-Star)"), ["K.mp4"])
    XCTAssertEqual(vm.clipCount(for: "Keep"), 1)
  }

  func testSortByFilenameDescending() {
    let vm = makeViewModel([makeClip("B.mp4"), makeClip("A.mp4"), makeClip("C.mp4")])
    vm.sortOption = .filename
    vm.sortAscending = false
    XCTAssertEqual(vm.filteredClips.map(\.currentFilename), ["C.mp4", "B.mp4", "A.mp4"])
  }

  // MARK: - Export scopes

  func testExportableClipsPerScopeUseOnlyCopiedClips() {
    var keep = makeClip("K.mp4"); keep.applyRating(5)
    var maybe = makeClip("M.mp4"); maybe.applyRating(3)
    var four = makeClip("F.mp4"); four.applyRating(4)
    var pendingKeep = makeClip("P.mp4", copied: false); pendingKeep.applyRating(5)
    let vm = makeViewModel([keep, maybe, four, pendingKeep])
    let coordinator = vm.exportCoordinator
    let url: (Clip) -> URL? = { URL(fileURLWithPath: $0.currentPath) }

    func names(_ scope: EditFolderExportScope, selection: Set<UUID> = []) -> Set<String> {
      Set(
        coordinator.exportableClips(
          for: scope, project: vm.project, activeSelectionIDs: selection, resolvedMediaURL: url
        ).map(\.currentFilename))
    }

    XCTAssertEqual(names(.keeps), ["K.mp4", "F.mp4"])
    XCTAssertEqual(names(.keepsAndMaybes), ["K.mp4", "F.mp4", "M.mp4"])
    XCTAssertEqual(names(.fourPlusStars), ["K.mp4", "F.mp4"])
    XCTAssertEqual(names(.selected, selection: [maybe.id, pendingKeep.id]), ["M.mp4"])
  }

  // MARK: - Edits made while background work runs

  func testRatingsMadeDuringResumeSurviveCheckpoints() throws {
    let done = makeClip("A.mp4")
    let pending = makeClip("B.mp4", copied: false)
    let vm = makeViewModel([done, pending])
    vm.ingestCheckpointBase = vm.project
    var snapshot = vm.project

    vm.selectedClipID = pending.id
    vm.selectedClipIDs = [done.id, pending.id]
    vm.setRating(5)
    vm.addProductionTagToSelection("Sermon")

    snapshot.clips[1].copyStatus = .copied
    snapshot.clips[1].verificationStatus = .verified
    snapshot.clips[1].duration = 12
    snapshot.verifiedClipCount = 2
    try vm.applyIngestCheckpoint(snapshot)

    XCTAssertEqual(vm.project.clips.map(\.rating), [5, 5])
    XCTAssertEqual(vm.project.clips[1].productionTags, ["Sermon"])
    XCTAssertEqual(vm.project.clips[1].verificationStatus, .verified)
    XCTAssertEqual(vm.project.clips[1].duration, 12)
    XCTAssertEqual(vm.project.verifiedClipCount, 2)

    let saved = try ProjectStore().load(from: folder)
    XCTAssertEqual(saved.clips.map(\.rating), [5, 5], "The project file keeps the edits too")
  }

  func testAnalysisResultKeepsRatingAndBackupWarning() {
    var clip = makeClip("A.mp4")
    var analyzed = clip
    analyzed.analysisStatus = .failed
    analyzed.focusScore = 80
    analyzed.errorMessage = "Local analysis failed"
    clip.applyRating(4)
    clip.customNotes = "Good take"
    clip.errorMessage = "Primary verified. Backup warning: Backup 1 is not connected."

    clip.adoptAnalysis(from: analyzed)

    XCTAssertEqual(clip.rating, 4)
    XCTAssertEqual(clip.cullStatus, .keep)
    XCTAssertEqual(clip.customNotes, "Good take")
    XCTAssertEqual(clip.focusScore, 80)
    XCTAssertEqual(clip.errorMessage, "Primary verified. Backup warning: Backup 1 is not connected.")
  }

  // MARK: - New Ingest

  func testStartIsIgnoredWhileAnIngestIsRunning() async throws {
    let destination = folder.appendingPathComponent("Out", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let vm = NewIngestViewModel()
    vm.sourceURL = folder.appendingPathComponent("Card", isDirectory: true)
    vm.destinationURL = destination
    vm.isIngesting = true

    let project = await vm.start(settings: AppSettings())

    XCTAssertNil(project)
    XCTAssertTrue(vm.isIngesting, "The running ingest is left alone")
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
  }

  func testCriticalWorkIsActiveOnlyWhileRunning() {
    let work = CriticalWork()
    XCTAssertFalse(work.isActive)
    let first = work.begin("first")
    let second = work.begin("second")
    work.end(first)
    XCTAssertTrue(work.isActive)
    work.end(second)
    XCTAssertFalse(work.isActive)
  }

  func testSpreadsheetReportsNeverContainFormulas() {
    XCTAssertEqual(LibraryExportCoordinator.escapeCSV("=HYPERLINK(\"x\")"), "\"'=HYPERLINK(\"\"x\"\")\"")
    XCTAssertEqual(LibraryExportCoordinator.escapeCSV("@note"), "\"'@note\"")
    XCTAssertEqual(LibraryExportCoordinator.escapeCSV("C0001.MP4"), "\"C0001.MP4\"")
  }
}
