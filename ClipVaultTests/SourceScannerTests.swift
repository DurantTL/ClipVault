import XCTest

@testable import SlateBox

final class SourceScannerTests: XCTestCase {
  private var card: URL!
  private let scanner = SourceScanner()

  override func setUpWithError() throws {
    card = FileManager.default.temporaryDirectory
      .appendingPathComponent("clipvault-scan-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: card)
  }

  private func addFile(_ relativePath: String, bytes: Int = 64) throws {
    let url = card.appendingPathComponent(relativePath)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0x1, count: bytes).write(to: url)
  }

  func testDetectsSonyLayoutAndScansOnlyClipFolder() throws {
    try addFile("PRIVATE/M4ROOT/CLIP/C0001.MP4")
    try addFile("PRIVATE/M4ROOT/CLIP/C0002.MP4")
    try addFile("stray-root-video.mp4")

    XCTAssertEqual(scanner.detectCardType(source: card), .sony)
    let videos = try scanner.scan(source: card, includeProxyFiles: false)

    XCTAssertEqual(videos.map(\.relativePath), [
      "PRIVATE/M4ROOT/CLIP/C0001.MP4",
      "PRIVATE/M4ROOT/CLIP/C0002.MP4"
    ], "a Sony card scans only PRIVATE/M4ROOT/CLIP, not the card root")
    XCTAssertTrue(videos.allSatisfy { $0.cardType == DetectedCardType.sony.rawValue })
    XCTAssertTrue(videos.allSatisfy { $0.sonyCardFolderPath != nil })
  }

  func testSonyProxySubExcludedByDefaultIncludedOnOptIn() throws {
    try addFile("PRIVATE/M4ROOT/CLIP/C0001.MP4")
    try addFile("PRIVATE/M4ROOT/SUB/C0001S03.MP4")

    let withoutProxies = try scanner.scan(source: card, includeProxyFiles: false)
    XCTAssertEqual(withoutProxies.map(\.relativePath), ["PRIVATE/M4ROOT/CLIP/C0001.MP4"])

    let withProxies = try scanner.scan(source: card, includeProxyFiles: true)
    XCTAssertEqual(withProxies.map(\.relativePath), [
      "PRIVATE/M4ROOT/CLIP/C0001.MP4",
      "PRIVATE/M4ROOT/SUB/C0001S03.MP4"
    ])
  }

  func testDetectsCanonDCIMAndIgnoresPhotoSidecars() throws {
    try addFile("DCIM/100CANON/MVI_0001.MP4")
    try addFile("DCIM/100CANON/IMG_0002.CR3")
    try addFile("DCIM/100CANON/MVI_0001.THM")
    try addFile("DCIM/100CANON/MVI_0001.XML")

    XCTAssertEqual(scanner.detectCardType(source: card), .canon)
    let videos = try scanner.scan(source: card, includeProxyFiles: false)

    XCTAssertEqual(videos.map(\.relativePath), ["DCIM/100CANON/MVI_0001.MP4"],
      "photo and sidecar formats must be ignored on Canon cards")
    XCTAssertTrue(videos.allSatisfy { $0.cardType == DetectedCardType.canon.rawValue })
  }

  func testGenericRecursiveScanWithRelativePathsAndNaturalSort() throws {
    try addFile("shoot/A10.mp4")
    try addFile("shoot/A2.mp4")
    try addFile("extra/B1.MOV")

    XCTAssertEqual(scanner.detectCardType(source: card), .generic)
    let videos = try scanner.scan(source: card, includeProxyFiles: false)

    XCTAssertEqual(videos.map(\.relativePath), [
      "extra/B1.MOV",
      "shoot/A2.mp4",
      "shoot/A10.mp4"
    ], "generic scans recurse and sort naturally, so A2 comes before A10")
    XCTAssertTrue(videos.allSatisfy { $0.size == 64 })
  }

  func testSkipsHiddenAndUnsupportedExtensions() throws {
    try addFile("clips/A001.mp4")
    try addFile("clips/.hidden.mp4")
    try addFile("clips/notes.txt")
    try addFile("clips/photo.jpg")

    let videos = try scanner.scan(source: card, includeProxyFiles: false)
    XCTAssertEqual(videos.map(\.relativePath), ["clips/A001.mp4"])
  }

  func testNetworkCapacityDoesNotUseImportantUsageEstimate() {
    XCTAssertEqual(
      VolumeCapacity.preferredAvailableCapacity(
        isLocal: false,
        important: 900,
        regular: 400,
        fileSystem: 300
      ),
      400
    )
  }

  func testLocalCapacityPrefersImportantUsageEstimate() {
    XCTAssertEqual(
      VolumeCapacity.preferredAvailableCapacity(
        isLocal: true,
        important: 900,
        regular: 400,
        fileSystem: 300
      ),
      900
    )
  }

  func testCapacityFallsBackToFilesystemValue() {
    XCTAssertEqual(
      VolumeCapacity.preferredAvailableCapacity(
        isLocal: false,
        important: nil,
        regular: nil,
        fileSystem: 300
      ),
      300
    )
  }

  func testProjectDestinationPreviewPathStaysInsideProject() {
    let destination = URL(fileURLWithPath: "/Volumes/NAS/Project", isDirectory: true)
    let storage = StoragePreferences.sourcePreviewDirectory(
      location: .projectDestination,
      destinationRoot: destination,
      customFolder: nil
    )

    XCTAssertEqual(
      storage?.directoryURL.path,
      "/Volumes/NAS/Project/.clipvault-cache/ingest-previews"
    )
    XCTAssertEqual(storage?.accessURL.path, destination.path)
  }

  func testDisabledSourcePreviewsHaveNoStorageDirectory() {
    XCTAssertNil(
      StoragePreferences.sourcePreviewDirectory(
        location: .disabled,
        destinationRoot: nil,
        customFolder: nil
      )
    )
  }

  func testCustomProjectThumbnailPathUsesProjectSpecificFolder() {
    let projectID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let custom = URL(fileURLWithPath: "/Volumes/Cache", isDirectory: true)
    let project = URL(fileURLWithPath: "/Volumes/NAS/Project", isDirectory: true)
    let storage = StoragePreferences.projectThumbnailDirectory(
      location: .customFolder,
      projectID: projectID,
      projectFolder: project,
      customFolder: custom
    )

    XCTAssertEqual(
      storage.directoryURL.path,
      "/Volumes/Cache/SlateBox/ProjectThumbnails/11111111-2222-3333-4444-555555555555"
    )
    XCTAssertEqual(storage.accessURL.path, custom.path)
  }

  func testProjectThumbnailDefaultStaysInsideProject() {
    let projectID = UUID()
    let project = URL(fileURLWithPath: "/Volumes/NAS/Project", isDirectory: true)
    let storage = StoragePreferences.projectThumbnailDirectory(
      location: .projectFolder,
      projectID: projectID,
      projectFolder: project,
      customFolder: nil
    )

    XCTAssertEqual(
      storage.directoryURL.path,
      "/Volumes/NAS/Project/.clipvault-cache/thumbnails"
    )
  }

  // MARK: - Files left behind

  func testLeftoversListEverythingTheScanSkipped() throws {
    try addFile("PRIVATE/M4ROOT/CLIP/C0001.MP4")
    try addFile("PRIVATE/M4ROOT/CLIP/C0001M01.XML")
    try addFile("PRIVATE/M4ROOT/SUB/C0001S03.MP4")
    try addFile("PRIVATE/M4ROOT/THMBNL/C0001T01.JPG")
    try addFile("DCIM/100MSDCF/DSC0001.ARW", bytes: 200)
    try addFile("DCIM/100MSDCF/DSC0002.JPG", bytes: 100)
    try addFile("AUDIO/ZOOM0001.WAV")
    try addFile("RED/A001.RDC/A001_001.R3D")
    try addFile("extra/clip.mov")
    try addFile("notes.txt")
    try addFile(".hidden")

    let videos = try scanner.scan(source: card, includeProxyFiles: false)
    let result = scanner.leftovers(source: card, excluding: videos)

    XCTAssertTrue(result.isComplete)
    let found = Dictionary(uniqueKeysWithValues: result.files.map { ($0.relativePath, $0.category) })
    XCTAssertEqual(found, [
      "PRIVATE/M4ROOT/CLIP/C0001M01.XML": .cameraData,
      "PRIVATE/M4ROOT/SUB/C0001S03.MP4": .proxy,
      "PRIVATE/M4ROOT/THMBNL/C0001T01.JPG": .cameraData,
      "DCIM/100MSDCF/DSC0001.ARW": .photo,
      "DCIM/100MSDCF/DSC0002.JPG": .photo,
      "AUDIO/ZOOM0001.WAV": .audio,
      "RED/A001.RDC/A001_001.R3D": .unsupportedVideo,
      "extra/clip.mov": .videoOutsideScan,
      "notes.txt": .other,
    ])

    let summary = LeftoverSummary(scan: result, unselected: videos)
    XCTAssertEqual(summary.groups.first { $0.category == .photo }?.count, 2)
    XCTAssertEqual(summary.groups.first { $0.category == .photo }?.bytes, 300)
    XCTAssertEqual(summary.message?.contains("1 clip not selected"), true)
    XCTAssertEqual(summary.message?.contains("proxy"), false)
  }

  func testRoutineCameraFilesDoNotWarnButAnUncheckedSourceDoes() throws {
    try addFile("PRIVATE/M4ROOT/CLIP/C0001.MP4")
    try addFile("PRIVATE/M4ROOT/CLIP/C0001M01.XML")
    let videos = try scanner.scan(source: card, includeProxyFiles: false)
    let result = scanner.leftovers(source: card, excluding: videos)

    XCTAssertEqual(result.files.count, 1)
    XCTAssertNil(LeftoverSummary(scan: result, unselected: []).message)
    XCTAssertNotNil(LeftoverSummary(scan: nil, unselected: []).message, "Never imply an unchecked source is clear")
  }

  func testLeftoverSummarySurvivesSavingAndBadValuesDoNotBlockOpening() throws {
    try addFile("DSC0001.JPG")
    var project = ClipVaultProject(name: "Test", projectFolderPath: card.path)
    project.leftovers = LeftoverSummary(scan: scanner.leftovers(source: card, excluding: []), unselected: [])
    project.leftovers?.isAcknowledged = true
    let data = try JSONEncoder().encode(project)
    XCTAssertEqual(try JSONDecoder().decode(ClipVaultProject.self, from: data).leftovers, project.leftovers)

    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["leftovers"] = ["groups": [["category": "fromTheFuture", "count": 1, "bytes": 1]]]
    let damaged = try JSONSerialization.data(withJSONObject: json)
    let reopened = try JSONDecoder().decode(ClipVaultProject.self, from: damaged)
    XCTAssertEqual(reopened.name, "Test")
    XCTAssertNil(reopened.leftovers)
  }

  func testCopyingOtherFilesLeavesOnlyProxiesBehind() throws {
    try addFile("PRIVATE/M4ROOT/CLIP/C0001.MP4")
    try addFile("PRIVATE/M4ROOT/CLIP/C0001M01.XML")
    try addFile("PRIVATE/M4ROOT/SUB/C0001S03.MP4")
    try addFile("DCIM/100MSDCF/DSC0001.ARW")
    let videos = try scanner.scan(source: card, includeProxyFiles: false)
    let result = scanner.leftovers(source: card, excluding: videos)

    XCTAssertEqual(
      Set(result.filesToCopy.map(\.relativePath)),
      ["PRIVATE/M4ROOT/CLIP/C0001M01.XML", "DCIM/100MSDCF/DSC0001.ARW"])
    XCTAssertEqual(result.withoutCopiedFiles.files.map(\.category), [.proxy])
  }

  // MARK: - Canon and Nikon

  func testCanonMoviesOutsideDCIMAreFound() throws {
    try addFile("DCIM/100EOSR5/5E0A0001.CR3")
    try addFile("DCIM/100EOSR5/5E0A0002.MP4")
    try addFile("XFVC/REEL_0001/A_0001C001.MP4")
    try addFile("CRM/REEL_0001/A_0001C002.CRM")
    try addFile("CONTENTS/CLIPS001/A001C003.MXF")
    try addFile("CONTENTS/CLIPS001/A001C003.XML")

    XCTAssertEqual(scanner.detectCardType(source: card), .canon)
    let videos = try scanner.scan(source: card, includeProxyFiles: false)
    XCTAssertEqual(Set(videos.map(\.relativePath)), [
      "DCIM/100EOSR5/5E0A0002.MP4",
      "XFVC/REEL_0001/A_0001C001.MP4",
      "CRM/REEL_0001/A_0001C002.CRM",
      "CONTENTS/CLIPS001/A001C003.MXF",
    ])
    let left = scanner.leftovers(source: card, excluding: videos)
    XCTAssertEqual(Set(left.files.map(\.category)), [.photo, .cameraData])
  }

  func testNikonRawAndItsProxyAreBothCopied() throws {
    try addFile("DCIM/100NCZ_9/DSC_0001.NEV")
    try addFile("DCIM/100NCZ_9/DSC_0001.MP4")
    try addFile("DCIM/100NCZ_9/DSC_0002.MOV")
    try addFile("DCIM/100NCZ_9/DSC_0003.NEF")
    try addFile("CLIPDATA/CLIP/A001.R3D")

    XCTAssertEqual(scanner.detectCardType(source: card), .nikon)
    let videos = try scanner.scan(source: card, includeProxyFiles: false)
    XCTAssertEqual(Set(videos.map { $0.url.lastPathComponent }), ["DSC_0001.NEV", "DSC_0001.MP4", "DSC_0002.MOV", "A001.R3D"])
    XCTAssertEqual(scanner.leftovers(source: card, excluding: videos).files.map(\.category), [.photo])
  }

  func testAVCHDRecordingsAreFound() throws {
    try addFile("DCIM/100CANON/IMG_0001.JPG")
    try addFile("PRIVATE/AVCHD/BDMV/STREAM/00000.MTS")
    try addFile("PRIVATE/AVCHD/BDMV/INDEX.BDM")

    let videos = try scanner.scan(source: card, includeProxyFiles: false)
    XCTAssertEqual(videos.map(\.relativePath), ["PRIVATE/AVCHD/BDMV/STREAM/00000.MTS"])
    let left = scanner.leftovers(source: card, excluding: videos)
    XCTAssertEqual(Set(left.files.map(\.category)), [.photo, .cameraData])
  }

  func testCameraMakerNeedsMoreThanADCIMFolder() throws {
    let cases: [(String, DetectedCardType?)] = [
      ("/Volumes/EOS_DIGITAL/DCIM/100CANON/MVI_0001.MP4", .canon),
      ("/Volumes/CARD/DCIM/101EOSR6/A.MP4", .canon),
      ("/Volumes/CARD/DCIM/100NIKON/DSC_0001.MOV", .nikon),
      ("/Volumes/CARD/DCIM/100NZ_6/DSC_0001.MOV", .nikon),
      ("/Volumes/CARD/DCIM/100ND850/DSC_0001.MOV", .nikon),
      ("/Volumes/CARD/DCIM/100D3500/DSC_0001.MOV", .nikon),
      ("/Volumes/CARD/DCIM/100MSDCF/A.MP4", nil),
      ("/Volumes/CARD/DCIM/100APPLE/IMG_0001.MOV", nil),
      ("/Volumes/CARD/DCIM/DJI_001/DJI_0001.MP4", nil),
      ("/Volumes/Office/CRM/Customers/Demo.mp4", nil),
    ]
    for (path, expected) in cases {
      XCTAssertEqual(SourceScanner.cameraMaker(ofPath: path), expected, path)
    }
    try addFile("DCIM/100APPLE/IMG_0001.MOV")
    XCTAssertEqual(scanner.detectCardType(source: card), .camera)
  }
}
