import AppKit
import SwiftUI
import XCTest

@testable import SlateBox

/// Draws the main screens with made-up projects, so a screen that crashes or
/// comes out blank fails here. Set SLATEBOX_SCREENS_DIR to keep the pictures.
@MainActor
final class ScreenTests: XCTestCase {
  private var folder: URL!
  private var savedMode: Any?

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("slatebox-screens-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    savedMode = UserDefaults.standard.object(forKey: ViewMode.storageKey)
  }

  override func tearDownWithError() throws {
    UserDefaults.standard.set(savedMode, forKey: ViewMode.storageKey)
    try? FileManager.default.removeItem(at: folder)
  }

  func testHome() throws {
    let done = try makeProject("Worship service")
    var stopped = try makeProject("Youth retreat")
    stopped.ingestStatus = .canceled
    let summaries = [
      RecentProjectSummary(path: "/tmp/a/.clipvault-project.json", project: done),
      RecentProjectSummary(path: "/tmp/b/.clipvault-project.json", project: stopped),
      RecentProjectSummary(path: "/Volumes/Archive/Camp meeting/.clipvault-project.json", project: nil),
    ]
    try draw(HomeView(vm: HomeViewModel(summaries: summaries), openProject: { _ in }), "home")
  }

  func testCopyScreens() throws {
    for mode in ViewMode.allCases {
      UserDefaults.standard.set(mode.rawValue, forKey: ViewMode.storageKey)
      let ingest = makeIngest()
      try draw(NewIngestView(vm: ingest, openProject: { _ in }), "copy-\(mode.rawValue)")
    }
  }

  func testSimpleCopyProgressAndResult() throws {
    let vm = makeIngest()
    func screen(_ finished: ClipVaultProject?) -> some View {
      SimpleIngestView(
        vm: vm, canStart: true, finished: finished, start: {}, close: {}, openFinished: {}, copyAnother: {},
        warnings: { EmptyView() })
    }
    try draw(screen(try makeProject("Worship service")), "copy-done")
    var stopped = try makeProject("Worship service")
    stopped.ingestStatus = .canceled
    try draw(screen(stopped), "copy-stopped")
    vm.isIngesting = true
    vm.progress = IngestProgress(
      currentFilename: "C0418.MP4", currentIndex: 5, totalCount: 9, copiedBytes: 58, totalBytes: 100,
      message: "Copying")
    try draw(screen(nil), "copy-progress")
  }

  func testLibraryScreens() throws {
    for mode in ViewMode.allCases {
      UserDefaults.standard.set(mode.rawValue, forKey: ViewMode.storageKey)
      var project = try makeProject("Worship service")
      project.clips[2].sections = [88, 90, 12, 85, 60].enumerated().map { index, steadiness in
        VideoSection(
          start: Double(index) * 23, end: Double(index + 1) * 23, sharpness: 83, steadiness: steadiness,
          brightness: 0.45, clipped: 0)
      }
      let vm = LibraryViewModel(project: project)
      vm.selectedClipID = vm.project.clips[2].id
      vm.selectedClipIDs = [vm.project.clips[2].id]
      try draw(LibraryView(viewModel: vm, openProject: { _ in }, goHome: {}), "library-\(mode.rawValue)")
    }
  }

  /// Flips the switch in one open window, at the smallest size the window allows.
  func testSwitchingViewsKeepsTheLibraryInsideItsWindow() throws {
    UserDefaults.standard.set(ViewMode.simple.rawValue, forKey: ViewMode.storageKey)
    let vm = LibraryViewModel(project: try makeProject("Worship service"))
    let size = NSSize(width: 1100, height: 720)
    let host = NSHostingView(
      rootView: LibraryView(viewModel: vm, openProject: { _ in }, goHome: {})
        .environmentObject(AppSettings()).frame(width: size.width, height: size.height))
    let window = NSWindow(
      contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.close() }

    for mode in [ViewMode.simple, .full, .simple, .full] {
      UserDefaults.standard.set(mode.rawValue, forKey: ViewMode.storageKey)
      RunLoop.current.run(until: Date().addingTimeInterval(0.5))
      host.layoutSubtreeIfNeeded()
      let split = try XCTUnwrap(firstSplitView(in: host))
      XCTAssertEqual(split.arrangedSubviews.count, mode == .full ? 3 : 1)
      XCTAssertLessThanOrEqual(split.frame.width, size.width, "\(mode.rawValue) view is cut off")
    }
  }

  private func firstSplitView(in view: NSView) -> NSSplitView? {
    if let split = view as? NSSplitView { return split }
    return view.subviews.lazy.compactMap { self.firstSplitView(in: $0) }.first
  }

  func testRatingAndTakes() throws {
    let vm = LibraryViewModel(project: try makeProject("Worship service"))
    try draw(SuggestedRatingsView(vm: vm), "ratings")
    try draw(SimilarTakesView(vm: vm), "takes")
    try draw(BestClipsView(vm: vm), "best")
    try draw(OnboardingView(finish: {}), "welcome", size: NSSize(width: 560, height: 500))
  }

  func testButtonsInEveryState() throws {
    func row(_ name: String, _ first: BrandButtonStyle, _ second: BrandButtonStyle) -> some View {
      HStack(spacing: 12) {
        Text(name).frame(width: 80, alignment: .leading)
        Button("Copy a Card") {}.buttonStyle(first)
        Button("Copy a Card") {}.buttonStyle(first).disabled(true)
        Button("Cancel") {}.buttonStyle(second)
        Button("Cancel") {}.buttonStyle(second).disabled(true)
      }
    }
    let sheet = VStack(alignment: .leading, spacing: 20) {
      ForEach([Color.brandPage, .brandPale], id: \.self) { page in
        VStack(alignment: .leading, spacing: 14) {
          row("Large", .brandLarge, .brandSecondaryLarge)
          row("Regular", .brand, .brandSecondary)
          row("Compact", .brandCompactPrimary, .brandCompact)
          HStack(spacing: 12) {
            BrandMenu(title: "Sort: Shot Time") { Button("Name") {} }
            BrandMenu(title: "Top 10", size: .regular) { Button("Top 5") {} }
            BrandSegmented(
              label: "Layout", options: [.init(value: 0, title: "Grid"), .init(value: 1, title: "Viewer")],
              selection: .constant(0))
            Button("7:40 to 8:22", systemImage: "play.fill") {}.buttonStyle(.brandLink)
          }
        }
        .padding(20)
        .background(page)
      }
    }
    try draw(sheet.background(Color.brandPage), "buttons", size: NSSize(width: 900, height: 620))
  }

  func testDialogs() throws {
    let vm = LibraryViewModel(project: try makeProject("Worship service"))
    vm.selectedClipIDs = Set(vm.project.clips.prefix(3).map(\.id))
    try draw(KeyboardShortcutsView(), "shortcuts", size: NSSize(width: 480, height: 520))
    try draw(BatchMetadataView(vm: vm), "batch", size: NSSize(width: 460, height: 560))
    try draw(AssistantsView(vm: vm), "assistants", size: NSSize(width: 1020, height: 680))
    UserDefaults.standard.set(ViewMode.full.rawValue, forKey: ViewMode.storageKey)
    try draw(
      LibraryView(viewModel: vm, openProject: { _ in }, goHome: {}), "library-smallest",
      size: NSSize(width: 1100, height: 720))
  }

  func testSettingsPages() throws {
    let key = "settingsSelectedTab"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    for page in ["ingest", "performance", "appearance"] {
      UserDefaults.standard.set(page, forKey: key)
      try draw(SettingsSheet(close: {}), "settings-\(page)", size: NSSize(width: 900, height: 760))
    }
  }

  /// Outlines need 3 to 1 against what is behind them, and text 4.5 to 1.
  func testButtonEdgesAndLabelsStandOut() throws {
    func luminance(_ color: Color, _ look: NSAppearance.Name) throws -> Double {
      var parts: [Double] = []
      try XCTUnwrap(NSAppearance(named: look)).performAsCurrentDrawingAppearance {
        if let rgb = NSColor(color).usingColorSpace(.sRGB) {
          parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
            let value = Double($0)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
          }
        }
      }
      XCTAssertEqual(parts.count, 3)
      guard parts.count == 3 else { return 0 }
      return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }
    let pairs: [(String, Color, Color, Double)] = [
      ("outline on page", .brandEdge, .brandPage, 3), ("outline on panel", .brandEdge, .brandPale, 3),
      ("stars", .brandStar, .brandPage, 3), ("main button", .white, .brandTeal, 4.5),
      ("other button", .brandInk, .brandPage, 4.5), ("disabled button", .brandMuted, .brandLine, 4.5),
      ("link", .brandText, .brandPale, 4.5), ("good", .brandGood, .brandPale, 4.5),
      ("warning", .brandWarning, .brandPale, 4.5), ("error", .brandDanger, .brandPale, 4.5),
    ]
    for look in [NSAppearance.Name.aqua, .darkAqua] {
      for (name, front, back, needed) in pairs {
        let a = try luminance(front, look)
        let b = try luminance(back, look)
        XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), needed, "\(name), \(look.rawValue)")
      }
    }
  }

  // MARK: - What the result screen says

  func testSettingsOpenedFromAProjectCanBeClosed() throws {
    try draw(SettingsSheet(close: {}), "settings", size: NSSize(width: 900, height: 760))

    var closed = false
    let window = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 760), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: SettingsSheet(close: { closed = true }).environmentObject(AppSettings()))
    window.orderFrontRegardless()
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    let escape = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    _ = window.performKeyEquivalent(with: escape)
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    window.contentView = nil
    window.close()
    XCTAssertTrue(closed, "Esc should press Done")
  }

  func testResultNeverClaimsMoreThanWasChecked() throws {
    var project = try makeProject("Worship service")
    let full = CopyOutcome(project: project, backupRoles: [])
    XCTAssertEqual(full.title, "Copied and verified")
    XCTAssertTrue(full.isComplete)

    let noBackup = CopyOutcome(project: project, backupRoles: [.backup1])
    XCTAssertFalse(noBackup.isComplete)
    XCTAssertTrue(noBackup.title.contains("backup is not finished"))

    project.clips[0].checksum = nil
    XCTAssertEqual(CopyOutcome(project: project, backupRoles: []).title, "Copied, sizes checked")

    project.ingestStatus = .canceled
    project.copiedClipCount = 3
    project.totalSelectedClips = 9
    let stopped = CopyOutcome(project: project, backupRoles: [])
    XCTAssertFalse(stopped.isComplete)
    XCTAssertTrue(stopped.detail.hasPrefix("3 of 9 clips"))
  }

  // MARK: - Made-up content

  private let start = Date(timeIntervalSince1970: 1_766_156_040)

  private func makePicture(_ index: Int) throws -> URL {
    let url = folder.appendingPathComponent("picture-\(index).png")
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 180, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let hue = CGFloat(index % 9) / 9
    NSGradient(
      starting: NSColor(hue: hue, saturation: 0.45, brightness: 0.35, alpha: 1),
      ending: NSColor(hue: hue, saturation: 0.35, brightness: 0.8, alpha: 1))?
      .draw(in: NSRect(x: 0, y: 0, width: 320, height: 180), angle: 60)
    NSColor(white: 0.1, alpha: 0.8).setFill()
    NSBezierPath(ovalIn: NSRect(x: 130, y: 70, width: 60, height: 70)).fill()
    NSBezierPath(roundedRect: NSRect(x: 100, y: -30, width: 120, height: 100), xRadius: 40, yRadius: 40).fill()
    NSGraphicsContext.restoreGraphicsState()
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    return url
  }

  private func makeProject(_ name: String) throws -> ClipVaultProject {
    let ratings = [5, 4, 0, 1, 3, 0, 0, 4, 0]
    let clips = try ratings.enumerated().map { index, rating -> Clip in
      let file = "C04\(12 + index).MP4"
      var clip = Clip(
        originalSourcePath: "/Volumes/CARD/\(file)", originalFilename: file,
        currentPath: folder.appendingPathComponent(file).path, currentFilename: file, relativePath: file,
        fileSize: Int64(3_100_000_000 + index * 1_700_000_000),
        createdAt: start.addingTimeInterval(Double(index) * 240))
      clip.copyStatus = .copied
      clip.verificationStatus = .verified
      clip.checksum = "abc"
      clip.duration = 42 + Double(index) * 37
      clip.width = 3840
      clip.frameRate = 24
      clip.thumbnailPath = try makePicture(index).path
      clip.thumbnailStatus = .generated
      clip.look = ClipLook.pack([1, Float(index / 3), 0, 0])
      clip.analysisStatus = .complete
      clip.analysisVersion = Clip.currentAnalysisVersion
      clip.sections = [
        VideoSection(
          start: 0, end: 40, sharpness: Double(95 - index * 6), steadiness: Double(90 - index * 5), brightness: 0.45,
          clipped: 0)
      ]
      clip.applyRating(rating)
      return clip
    }
    var project = ClipVaultProject(name: name, projectFolderPath: folder.path, clips: clips)
    project.createdAt = start
    project.ingestStatus = .complete
    project.copiedClipCount = clips.count
    project.totalSelectedClips = clips.count
    return project
  }

  private func makeIngest() -> NewIngestViewModel {
    let vm = NewIngestViewModel()
    func session(_ title: String, _ count: Int, _ size: Int64) -> IngestSession {
      let clips = (0..<count).map { index in
        ScannedVideo(
          url: URL(fileURLWithPath: "/Volumes/A-CAM/C04\(10 + index).MP4"), filename: "C04\(10 + index).MP4",
          fileSize: size, createdAt: start, modifiedAt: start, duration: nil, cameraType: "Sony", sourceRelativePath: "C04\(10 + index).MP4")
      }
      return IngestSession(
        title: title, date: start, startTime: start, endTime: start.addingTimeInterval(3600), clips: clips,
        totalSize: size * Int64(count), cameraType: "Sony", sourceVolumeName: "A-CAM")
    }
    vm.sourceURL = URL(fileURLWithPath: "/Volumes/A-CAM")
    vm.sessions = [session("Sound check", 3, 4_500_000_000), session("Worship service", 9, 18_100_000_000)]
    return vm
  }

  // MARK: - Drawing

  private func draw<Content: View>(
    _ view: Content, _ name: String, size: NSSize = NSSize(width: 1280, height: 820)
  ) throws {
    for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let host = NSHostingView(
        rootView: view.environmentObject(AppSettings()).tint(.brandTeal).frame(width: size.width, height: size.height))
      let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: appearance)
      window.contentView = host
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      host.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      window.contentView = nil
      window.close()

      var colors = Set<String>()
      for x in stride(from: 10, to: rep.pixelsWide, by: 23) {
        for y in stride(from: 10, to: rep.pixelsHigh, by: 23) {
          if let color = rep.colorAt(x: x, y: y) {
            colors.insert("\(Int(color.redComponent * 20)),\(Int(color.greenComponent * 20)),\(Int(color.blueComponent * 20))")
          }
        }
      }
      XCTAssertGreaterThan(colors.count, 3, "\(name) in \(suffix) looks blank")

      if let path = ProcessInfo.processInfo.environment["SLATEBOX_SCREENS_DIR"] {
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
          .write(to: output.appendingPathComponent("\(name)-\(suffix).png"))
      }
    }
  }
}
