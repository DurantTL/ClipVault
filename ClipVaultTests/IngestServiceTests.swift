import XCTest

@testable import SlateBox

final class IngestServiceTests: XCTestCase {
  private var directory: URL!
  private var sourceRoot: URL!
  private var destinationRoot: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("clipvault-ingest-test-\(UUID().uuidString)", isDirectory: true)
    sourceRoot = directory.appendingPathComponent("Source", isDirectory: true)
    destinationRoot = directory.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func makeSettings() -> AppSettings {
    let settings = AppSettings()
    settings.verificationModeRaw = VerificationMode.fast.rawValue
    settings.generateThumbnailsDuringIngest = false
    settings.renameFilesDuringIngest = false
    settings.preserveSourceStructure = false
    settings.backupTransferMode = "Primary only"
    return settings
  }

  private func addSourceVideo(
    _ relativePath: String, bytes: Int = 128, exists: Bool = true
  ) throws -> SourceVideo {
    let url = sourceRoot.appendingPathComponent(relativePath)
    if exists {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
    }
    return SourceVideo(
      url: url,
      relativePath: relativePath,
      size: Int64(bytes),
      createdAt: nil,
      modifiedAt: nil,
      sonyCardFolderPath: nil,
      cardType: DetectedCardType.generic.rawValue
    )
  }

  private func ingest(
    _ videos: [SourceVideo],
    settings: AppSettings,
    progress: @escaping @MainActor (IngestProgress) -> Void = { _ in }
  ) async throws -> (ClipVaultProject, IngestService) {
    let service = IngestService()
    let project = try await service.ingest(
      name: "Ingest Test",
      shootName: "",
      source: sourceRoot,
      destination: destinationRoot,
      videos: videos,
      bookmarks: (nil, nil),
      settings: settings,
      cameraCardMetadata: IngestCameraCardMetadata(),
      progress: progress
    )
    return (project, service)
  }

  func testIngestRejectsTraversalProjectNameAndWritesNothingOutside() async throws {
    let videos = [try addSourceVideo("C0001.MP4")]
    let service = IngestService()
    do {
      _ = try await service.ingest(
        name: "../Escaped",
        shootName: "",
        source: sourceRoot,
        destination: destinationRoot,
        videos: videos,
        bookmarks: (nil, nil),
        settings: makeSettings(),
        cameraCardMetadata: IngestCameraCardMetadata(),
        progress: { _ in }
      )
      XCTFail("Expected a path validation error")
    } catch let error as PathValidationError {
      XCTAssertEqual(error, .invalidCharacters("Project name"))
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: directory.appendingPathComponent("Escaped").path))
    let contents = try FileManager.default.contentsOfDirectory(atPath: destinationRoot.path)
    XCTAssertTrue(contents.isEmpty)
  }

  func testIngestRefusesDestinationInsideSourceAndWritesNothingToIt() async throws {
    let videos = [try addSourceVideo("C0001.MP4")]
    let insideSource = sourceRoot.appendingPathComponent("Ingests", isDirectory: true)
    try FileManager.default.createDirectory(at: insideSource, withIntermediateDirectories: true)
    let before = try FileManager.default.contentsOfDirectory(atPath: sourceRoot.path).sorted()

    do {
      _ = try await IngestService().ingest(
        name: "Ingest Test",
        shootName: "",
        source: sourceRoot,
        destination: insideSource,
        videos: videos,
        bookmarks: (nil, nil),
        settings: makeSettings(),
        cameraCardMetadata: IngestCameraCardMetadata(),
        progress: { _ in }
      )
      XCTFail("Expected the destination-on-source error")
    } catch let error as PathValidationError {
      XCTAssertEqual(error, .destinationOnSource)
    }

    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sourceRoot.path).sorted(), before)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: insideSource.path).isEmpty)
  }

  func testRetryBackupsCopiesOnlyMissingBackupsAndKeepsPrimaryVerified() async throws {
    let settings = makeSettings()
    // AppSettings is backed by UserDefaults, so put the user's values back.
    let previous = (
      settings.backupTransferMode, settings.backupDestination1Path,
      settings.backupDestination1BookmarkBase64
    )
    defer {
      settings.backupTransferMode = previous.0
      settings.backupDestination1Path = previous.1
      settings.backupDestination1BookmarkBase64 = previous.2
    }
    let backupRoot = directory.appendingPathComponent("Backup", isDirectory: true)
    settings.backupTransferMode = "Primary + Backup 1"
    settings.backupDestination1Path = backupRoot.path
    settings.backupDestination1BookmarkBase64 = ""

    // Backup folder is missing at ingest time, so the backup fails but the
    // primary must stay verified.
    let (project, service) = try await ingest([try addSourceVideo("C0001.MP4")], settings: settings)
    let first = try XCTUnwrap(project.clips.first)
    XCTAssertEqual(first.verificationStatus, .verified)
    XCTAssertEqual(first.destinationRecord(for: .primary)?.verificationState, .verified)
    XCTAssertEqual(first.destinationRecord(for: .backup1)?.verificationState, .failed)
    XCTAssertEqual(first.errorMessage?.hasPrefix("Primary verified. Backup warning:"), true)

    // Reconnect the backup and retry: only the backup is copied.
    try FileManager.default.createDirectory(at: backupRoot, withIntermediateDirectories: true)
    let repaired = try await service.retryBackups(project: project, settings: settings, progress: { _ in })
    let fixed = try XCTUnwrap(repaired.clips.first)
    XCTAssertEqual(fixed.destinationRecord(for: .backup1)?.verificationState, .verified)
    XCTAssertEqual(fixed.destinationRecord(for: .primary)?.verificationState, .verified)
    XCTAssertEqual(fixed.verifiedDestinationCount, 2)
    XCTAssertNil(fixed.errorMessage, "The stale backup warning is cleared once the backup verifies")
    let projectFolderName = URL(fileURLWithPath: repaired.projectFolderPath).lastPathComponent
    let backedUp = backupRoot.appendingPathComponent(projectFolderName).appendingPathComponent("C0001.MP4")
    XCTAssertTrue(FileManager.default.fileExists(atPath: backedUp.path))

    // A second retry must not re-copy a verified backup.
    let stamp = fixed.destinationRecord(for: .backup1)?.updatedAt
    let again = try await service.retryBackups(project: repaired, settings: settings, progress: { _ in })
    XCTAssertEqual(again.clips.first?.destinationRecord(for: .backup1)?.updatedAt, stamp)
    let copies = try FileManager.default.contentsOfDirectory(
      atPath: backupRoot.appendingPathComponent(projectFolderName).path)
    XCTAssertEqual(copies, ["C0001.MP4"])
  }

  func testIngestCopiesVerifiesAndStaysReopenable() async throws {
    let videos = [
      try addSourceVideo("C0001.MP4"),
      try addSourceVideo("C0002.MP4", bytes: 256),
    ]

    let (project, _) = try await ingest(videos, settings: makeSettings())

    XCTAssertEqual(project.ingestStatus, .complete)
    XCTAssertFalse(project.ingestIncomplete)
    XCTAssertEqual(project.copiedClipCount, 2)
    XCTAssertEqual(project.verifiedClipCount, 2)
    XCTAssertEqual(project.failedClipCount, 0)
    XCTAssertEqual(project.pendingClipCount, 0)

    for clip in project.clips {
      XCTAssertEqual(clip.verificationStatus, .verified)
      XCTAssertTrue(FileManager.default.fileExists(atPath: clip.currentPath))
      XCTAssertEqual(
        try Data(contentsOf: URL(fileURLWithPath: clip.currentPath)),
        try Data(contentsOf: URL(fileURLWithPath: clip.sourcePath))
      )
      XCTAssertTrue(FileManager.default.fileExists(atPath: clip.sourcePath), "source must remain")
    }

    let metadataFile = URL(fileURLWithPath: project.projectFolderPath)
      .appendingPathComponent(AppBrand.metadataFileName)
    XCTAssertTrue(FileManager.default.fileExists(atPath: metadataFile.path))
  }

  func testIngestIsolatesPerClipFailuresAndContinues() async throws {
    let videos = [
      try addSourceVideo("C0001.MP4"),
      try addSourceVideo("MISSING.MP4", exists: false),
      try addSourceVideo("C0003.MP4"),
    ]

    let (project, _) = try await ingest(videos, settings: makeSettings())

    XCTAssertEqual(project.ingestStatus, .incomplete)
    XCTAssertTrue(project.ingestIncomplete)
    XCTAssertTrue(project.canResumeIngest)
    XCTAssertEqual(project.failedClipCount, 1)
    XCTAssertEqual(project.copiedClipCount, 2)
    XCTAssertEqual(project.pendingClipCount, 0)

    let failed = project.clips.first { $0.originalFilename == "MISSING.MP4" }
    XCTAssertEqual(failed?.copyStatus, .failed)
    XCTAssertNotNil(failed?.errorMessage)

    let survivors = project.clips.filter { $0.originalFilename != "MISSING.MP4" }
    XCTAssertTrue(survivors.allSatisfy { $0.verificationStatus == .verified })
  }

  func testIngestUsesSafeNamesForCollidingFlatFilenames() async throws {
    let videos = [
      try addSourceVideo("DAY1/C0001.MP4"),
      try addSourceVideo("DAY2/C0001.MP4", bytes: 256),
    ]

    let (project, _) = try await ingest(videos, settings: makeSettings())

    XCTAssertEqual(project.verifiedClipCount, 2)
    let filenames = Set(project.clips.map(\.currentFilename))
    XCTAssertEqual(filenames, ["C0001.MP4", "C0001_1.MP4"])
    for clip in project.clips {
      XCTAssertEqual(
        try Data(contentsOf: URL(fileURLWithPath: clip.currentPath)),
        try Data(contentsOf: URL(fileURLWithPath: clip.sourcePath))
      )
    }
  }

  func testCancelDuringIngestLeavesResumableProject() async throws {
    let videos = [
      try addSourceVideo("C0001.MP4"),
      try addSourceVideo("C0002.MP4"),
      try addSourceVideo("C0003.MP4"),
    ]

    var service: IngestService!
    service = IngestService()
    let project = try await service.ingest(
      name: "Cancel Test",
      shootName: "",
      source: sourceRoot,
      destination: destinationRoot,
      videos: videos,
      bookmarks: (nil, nil),
      settings: makeSettings(),
      cameraCardMetadata: IngestCameraCardMetadata(),
      progress: { update in
        if update.currentIndex >= 2 { service.cancel() }
      }
    )

    XCTAssertEqual(project.ingestStatus, .canceled)
    XCTAssertTrue(project.ingestIncomplete)
    XCTAssertTrue(project.canResumeIngest)
    XCTAssertGreaterThanOrEqual(project.copiedClipCount, 1)
    XCTAssertGreaterThanOrEqual(project.pendingClipCount, 1)

    // The project metadata file exists on disk, so the partial ingest can be reopened.
    let metadataFile = URL(fileURLWithPath: project.projectFolderPath)
      .appendingPathComponent(AppBrand.metadataFileName)
    XCTAssertTrue(FileManager.default.fileExists(atPath: metadataFile.path))

    // Sources are untouched by cancellation.
    for video in videos {
      XCTAssertTrue(FileManager.default.fileExists(atPath: video.url.path))
    }
  }

  func testDestinationCapacityPreflightBlocksOnlyKnownInsufficientSpace() {
    XCTAssertEqual(
      VolumeCapacity.preflightStatus(requiredBytes: 2_000, availableBytes: nil),
      .unknown
    )
    XCTAssertEqual(
      VolumeCapacity.preflightStatus(
        requiredBytes: 2_000,
        availableBytes: 1_999,
        reserveBytes: 500
      ),
      .insufficient
    )
    XCTAssertEqual(
      VolumeCapacity.preflightStatus(
        requiredBytes: 2_000,
        availableBytes: 2_200,
        reserveBytes: 500
      ),
      .lowAfterIngest
    )
    XCTAssertEqual(
      VolumeCapacity.preflightStatus(
        requiredBytes: 2_000,
        availableBytes: 2_500,
        reserveBytes: 500
      ),
      .sufficient
    )
  }

  func testStorageRecoveryProducesActionableMessages() {
    let outOfSpace = CocoaError(.fileWriteOutOfSpace)
    XCTAssertEqual(StorageRecovery.classify(outOfSpace), .outOfSpace)
    XCTAssertTrue(
      StorageRecovery.message(for: outOfSpace, operation: .ingest)
        .localizedCaseInsensitiveContains("resume")
    )

    let permission = CocoaError(.fileWriteNoPermission)
    XCTAssertEqual(StorageRecovery.classify(permission), .permissionLost)
    XCTAssertTrue(
      StorageRecovery.message(for: permission, operation: .projectSave)
        .localizedCaseInsensitiveContains("retry")
    )

    let unavailable = CocoaError(.fileReadNoSuchFile)
    XCTAssertEqual(StorageRecovery.classify(unavailable), .unavailable)
    XCTAssertTrue(
      StorageRecovery.message(for: unavailable, operation: .resumeIngest)
        .localizedCaseInsensitiveContains("reconnect")
    )
  }

  func testResumeSetsAsideCorruptCopyAndCopiesAgain() async throws {
    let settings = makeSettings()
    var (project, service) = try await ingest([try addSourceVideo("C0001.MP4")], settings: settings)
    XCTAssertNotNil(project.clips[0].ingestDate)
    let copy = URL(fileURLWithPath: project.clips[0].currentPath)
    let corrupt = Data(repeating: 0xFF, count: 128)
    try corrupt.write(to: copy)
    project.clips[0].copyStatus = .failed
    project.clips[0].verificationStatus = .failed
    project.ingestStatus = .incomplete

    let resumed = try await service.resume(
      project: project, sourceRoot: sourceRoot, settings: settings, progress: { _ in })

    XCTAssertEqual(resumed.ingestStatus, .complete)
    XCTAssertEqual(resumed.clips[0].verificationStatus, .verified)
    XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: sourceRoot.appendingPathComponent("C0001.MP4")))
    XCTAssertEqual(
      try Data(contentsOf: copy.appendingPathExtension("unverified")), corrupt,
      "The bad copy is kept, not deleted")
  }

  func testResumeNeverTouchesAnUnrelatedFileAtAPendingPath() async throws {
    let settings = makeSettings()
    var (project, service) = try await ingest([try addSourceVideo("C0001.MP4")], settings: settings)
    let path = URL(fileURLWithPath: project.clips[0].currentPath)
    let unrelated = Data(repeating: 0xAA, count: 40)
    try unrelated.write(to: path)
    project.clips[0].copyStatus = .pending
    project.clips[0].verificationStatus = .pending
    project.ingestStatus = .canceled

    let resumed = try await service.resume(
      project: project, sourceRoot: sourceRoot, settings: settings, progress: { _ in })

    XCTAssertEqual(try Data(contentsOf: path), unrelated)
    XCTAssertEqual(resumed.clips[0].currentFilename, "C0001_1.MP4")
    XCTAssertEqual(resumed.clips[0].relativePath, "C0001_1.MP4")
    XCTAssertEqual(resumed.clips[0].verificationStatus, .verified)
  }

  func testBackupInsideSourceIsRefusedAndNothingIsWrittenThere() async throws {
    let settings = makeSettings()
    let previous = (
      settings.backupTransferMode, settings.backupDestination1Path,
      settings.backupDestination1BookmarkBase64
    )
    defer {
      settings.backupTransferMode = previous.0
      settings.backupDestination1Path = previous.1
      settings.backupDestination1BookmarkBase64 = previous.2
    }
    let backupRoot = sourceRoot.appendingPathComponent("Backup", isDirectory: true)
    try FileManager.default.createDirectory(at: backupRoot, withIntermediateDirectories: true)
    settings.backupTransferMode = "Primary + Backup 1"
    settings.backupDestination1Path = backupRoot.path
    settings.backupDestination1BookmarkBase64 = ""

    let (project, service) = try await ingest([try addSourceVideo("C0001.MP4")], settings: settings)
    XCTAssertEqual(project.clips[0].verificationStatus, .verified)
    XCTAssertEqual(project.clips[0].destinationRecord(for: .backup1)?.verificationState, .failed)

    let retried = try await service.retryBackups(project: project, settings: settings, progress: { _ in })
    XCTAssertEqual(retried.clips[0].destinationRecord(for: .backup1)?.verificationState, .failed)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: backupRoot.path).isEmpty)
  }

  func testFullChecksumIngestRecordsTheSameChecksumForPrimaryAndBackup() async throws {
    let settings = makeSettings()
    let previous = (
      settings.backupTransferMode, settings.backupDestination1Path,
      settings.backupDestination1BookmarkBase64
    )
    defer {
      settings.backupTransferMode = previous.0
      settings.backupDestination1Path = previous.1
      settings.backupDestination1BookmarkBase64 = previous.2
    }
    let backupRoot = directory.appendingPathComponent("Backup", isDirectory: true)
    try FileManager.default.createDirectory(at: backupRoot, withIntermediateDirectories: true)
    settings.usesFullChecksums = true
    settings.backupTransferMode = "Primary + Backup 1"
    settings.backupDestination1Path = backupRoot.path
    settings.backupDestination1BookmarkBase64 = ""

    let (project, _) = try await ingest([try addSourceVideo("C0001.MP4")], settings: settings)

    let clip = project.clips[0]
    let checksum = try XCTUnwrap(clip.checksum)
    XCTAssertEqual(clip.destinationRecord(for: .primary)?.verificationMethod, .sha256)
    XCTAssertEqual(clip.destinationRecord(for: .backup1)?.verificationMethod, .sha256)
    XCTAssertEqual(clip.destinationRecord(for: .backup1)?.checksum, checksum)
  }

  func testCancelDuringVerificationCanBeResumed() async throws {
    let settings = makeSettings()
    settings.usesFullChecksums = true
    let service = IngestService()
    let video = try addSourceVideo("C0001.MP4")
    let canceled = try await service.ingest(
      name: "Cancel Verify", shootName: "", source: sourceRoot, destination: destinationRoot,
      videos: [video], bookmarks: (nil, nil), settings: settings,
      cameraCardMetadata: IngestCameraCardMetadata(),
      progress: { update in
        if update.message == "Verifying" { service.cancel() }
      })
    XCTAssertEqual(canceled.ingestStatus, .canceled)
    XCTAssertNotEqual(canceled.clips[0].verificationStatus, .verified)
    XCTAssertEqual(canceled.clips[0].copyStatus, .copied)

    let resumed = try await service.resume(
      project: canceled, sourceRoot: sourceRoot, settings: settings, progress: { _ in })

    XCTAssertEqual(resumed.ingestStatus, .complete)
    XCTAssertEqual(resumed.clips[0].currentFilename, "C0001.MP4", "The finished copy is reused")
  }

  // MARK: - Photos, audio and other files

  private func addExtra(_ relativePath: String, bytes: Int = 90) throws -> ExtraFile {
    _ = try addSourceVideo(relativePath, bytes: bytes)
    return ExtraFile(sourceRelativePath: relativePath, size: Int64(bytes))
  }

  private func ingestExtras(
    _ extras: [ExtraFile], videos: [SourceVideo], settings: AppSettings, service: IngestService,
    progress: @escaping @MainActor (IngestProgress) -> Void = { _ in }
  ) async throws -> ClipVaultProject {
    try await service.ingest(
      name: "Extras", shootName: "", source: sourceRoot, destination: destinationRoot,
      videos: videos, bookmarks: (nil, nil), settings: settings,
      cameraCardMetadata: IngestCameraCardMetadata(), extraFiles: extras, progress: progress)
  }

  func testOtherFilesAreCopiedVerifiedAndBackedUp() async throws {
    let settings = makeSettings()
    let previous = (
      settings.backupTransferMode, settings.backupDestination1Path,
      settings.backupDestination1BookmarkBase64
    )
    defer {
      settings.backupTransferMode = previous.0
      settings.backupDestination1Path = previous.1
      settings.backupDestination1BookmarkBase64 = previous.2
    }
    let backupRoot = directory.appendingPathComponent("Backup", isDirectory: true)
    settings.usesFullChecksums = true
    settings.backupTransferMode = "Primary + Backup 1"
    settings.backupDestination1Path = backupRoot.path
    settings.backupDestination1BookmarkBase64 = ""
    let extras = [try addExtra("DCIM/100/DSC1.JPG"), try addExtra("empty.txt", bytes: 0)]
    let service = IngestService()

    // The backup is missing at first, then retried without reading the source.
    let project = try await ingestExtras(
      extras, videos: [try addSourceVideo("C0001.MP4")], settings: settings, service: service)

    XCTAssertEqual(project.ingestStatus, .complete)
    XCTAssertEqual(project.clips.count, 1, "Other files are not clips")
    let folder = URL(fileURLWithPath: project.projectFolderPath)
    XCTAssertEqual(
      try Data(contentsOf: folder.appendingPathComponent("Other Files/DCIM/100/DSC1.JPG")),
      try Data(contentsOf: sourceRoot.appendingPathComponent("DCIM/100/DSC1.JPG")))
    XCTAssertEqual(project.extraFiles.map { $0.record(for: .primary)?.verificationMethod }, [.sha256, .sha256])
    XCTAssertEqual(project.extraFilesMissingBackups(configured: [.backup1]), 2)

    try FileManager.default.createDirectory(at: backupRoot, withIntermediateDirectories: true)
    let repaired = try await service.retryBackups(project: project, settings: settings, progress: { _ in })
    XCTAssertEqual(repaired.extraFilesMissingBackups(configured: [.backup1]), 0)
    XCTAssertTrue(FileManager.default.fileExists(
      atPath: backupRoot.appendingPathComponent("\(folder.lastPathComponent)/Other Files/DCIM/100/DSC1.JPG").path))
    XCTAssertEqual(try ProjectStore().load(from: folder).extraFiles.map(\.isVerified), [true, true])
  }

  func testCanceledAndFailedOtherFilesKeepTheProjectResumable() async throws {
    let settings = makeSettings()
    let service = IngestService()
    let extras = [try addExtra("A.WAV"), try addExtra("B.WAV"), try addExtra("C.WAV")]
    let canceled = try await ingestExtras(
      extras, videos: [try addSourceVideo("C0001.MP4")], settings: settings, service: service,
      progress: { if $0.currentFilename == "B.WAV" { service.cancel() } })
    XCTAssertEqual(canceled.ingestStatus, .canceled)
    XCTAssertEqual(canceled.verifiedClipCount, 1)
    XCTAssertFalse(canceled.unverifiedExtraFiles.isEmpty)

    let missing = sourceRoot.appendingPathComponent("C.WAV")
    let aside = directory.appendingPathComponent("C.WAV")
    try FileManager.default.moveItem(at: missing, to: aside)
    let partial = try await service.resume(
      project: canceled, sourceRoot: sourceRoot, settings: settings, progress: { _ in })
    XCTAssertEqual(partial.ingestStatus, .incomplete)
    XCTAssertEqual(partial.unverifiedExtraFiles.map(\.sourceRelativePath), ["C.WAV"])
    XCTAssertNotNil(partial.unverifiedExtraFiles.first?.record(for: .primary)?.errorMessage)

    try FileManager.default.moveItem(at: aside, to: missing)
    let finished = try await service.resume(
      project: partial, sourceRoot: sourceRoot, settings: settings, progress: { _ in })
    XCTAssertEqual(finished.ingestStatus, .complete)
    XCTAssertTrue(finished.unverifiedExtraFiles.isEmpty)
    let names = try FileManager.default.contentsOfDirectory(
      atPath: URL(fileURLWithPath: finished.projectFolderPath).appendingPathComponent("Other Files").path)
    XCTAssertEqual(names.sorted(), ["A.WAV", "B.WAV", "C.WAV"], "No partial or duplicate files remain")
  }

  func testSourceWithOnlyOtherFilesCanBeIngested() async throws {
    let project = try await ingestExtras(
      [try addExtra("ZOOM0001.WAV")], videos: [], settings: makeSettings(), service: IngestService())
    XCTAssertEqual(project.ingestStatus, .complete)
    XCTAssertTrue(project.clips.isEmpty)
    XCTAssertTrue(project.unverifiedExtraFiles.isEmpty)
  }

  func testRenamedRawAndProxyKeepTheSameNumber() async throws {
    let videos = [
      try addSourceVideo("DCIM/100NCZ_9/DSC_0001.MP4"),
      try addSourceVideo("DCIM/100NCZ_9/DSC_0001.NEV", bytes: 300),
      try addSourceVideo("DCIM/100NCZ_9/DSC_0002.MOV"),
    ]
    let settings = makeSettings()
    let renamed = settings.renameFilesDuringIngest
    defer { settings.renameFilesDuringIngest = renamed }
    settings.renameFilesDuringIngest = true

    let (project, _) = try await ingest(videos, settings: settings)

    let names = project.clips.map { ($0.currentFilename as NSString).deletingPathExtension }
    XCTAssertEqual(names[0], names[1])
    XCTAssertTrue(names[1].hasSuffix("-0001"))
    XCTAssertTrue(names[2].hasSuffix("-0002"))
    XCTAssertTrue(project.clips.allSatisfy { $0.verificationStatus == .verified })
  }

  func testResumeNeverReadsOutsideTheSource() async throws {
    let secret = directory.appendingPathComponent("private.mp4")
    try Data([1, 2, 3]).write(to: secret)
    let (project, service) = try await ingest([try addSourceVideo("A.mp4", exists: false)], settings: makeSettings())
    var crafted = project
    crafted.clips[0].sourceRelativePath = "../private.mp4"

    let resumed = try await service.resume(
      project: crafted, sourceRoot: sourceRoot, settings: makeSettings()) { _ in }

    XCTAssertEqual(resumed.clips[0].verificationStatus, .failed)
    XCTAssertFalse(FileManager.default.fileExists(atPath: resumed.clips[0].currentPath))
  }

  func testCopiedProjectOpensAndSavesInItsOwnFolder() async throws {
    let (project, _) = try await ingest([try addSourceVideo("A.mp4")], settings: makeSettings())
    let original = URL(fileURLWithPath: project.projectFolderPath)
    let copy = directory.appendingPathComponent("Copy of project", isDirectory: true)
    try FileManager.default.copyItem(at: original, to: copy)
    let originalFile = original.appendingPathComponent(ProjectStore.metadataName)
    let before = try Data(contentsOf: originalFile)

    let store = ProjectStore()
    var opened = try store.load(from: copy)
    XCTAssertTrue(SafeFilename.isContained(URL(fileURLWithPath: opened.clips[0].currentPath), in: copy))
    opened.clips[0].applyRating(5)
    try store.save(opened)

    XCTAssertEqual(try Data(contentsOf: originalFile), before, "The original must not change")
    XCTAssertEqual(try store.load(from: copy).clips[0].rating, 5)
  }
}
