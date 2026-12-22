import AppKit
import Foundation

@MainActor final class NewIngestViewModel: ObservableObject {
  static let rememberedSourceBookmarksKey = "rememberedSourceBookmarks"
  static let rememberedManualSourcePathsKey = "rememberedManualSourcePaths"
  @Published var sourceURL: URL?
  @Published var destinationURL: URL? {
    didSet { updateWindowCleanupDestination() }
  }
  @Published var projectName = "" {
    didSet { updateWindowCleanupDestination() }
  }
  @Published var shootName = "" {
    didSet { updateWindowCleanupDestination() }
  }
  @Published var videos: [SourceVideo] = []
  @Published var sessions: [IngestSession] = []
  @Published var progress = IngestProgress()
  @Published var error: String?
  @Published var isIngesting = false
  @Published var isScanning = false
  /// Files on the source that this app will not copy; nil until checked.
  @Published var leftovers: LeftoverScan?
  @Published var isCheckingLeftovers = false
  @Published var canceledSummary: String?
  @Published var detectedCardType: DetectedCardType = .generic
  @Published var destinationFreeSpace: Int64?
  @Published var groupingMode: IngestGroupingMode = .dateAndGap
  @Published var timeGap: IngestTimeGap = .ninety
  @Published var alreadyImportedMode: AlreadyImportedMode = .skipAlreadyCopied
  @Published var selectDate = Date()
  @Published var sourceOptions: [SourceVolumeOption] = []
  @Published var recentManualSources: [SourceVolumeOption] = []
  @Published var selectedSourceID: String?
  @Published var cameraCardMetadata = IngestCameraCardMetadata()
  /// When true, Selection stays locked to preflight `.newMedia` clips and is
  /// re-applied whenever Preflight results refresh (Select New Only mode).
  @Published var prefersNewOnlySelection = false

  /// Backup problems found by `refreshBackupIssues`. A blocking issue keeps
  /// Start Ingest disabled; warnings do not.
  @Published var backupBlockingIssue: String?
  @Published var backupWarnings: [String] = []

  let scanner = SourceScanner()
  let volumeSourceService = VolumeSourceService()
  let bookmarks = SecurityScopedBookmarkManager()
  let ingestService = IngestService()
  let ingestPreviewThumbnails = IngestPreviewThumbnailService()
  let windowPreviewCleanup = IngestWindowPreviewCleanup()
  var queuedPreviewThumbnailIDs = Set<UUID>()
  var pendingPreviewThumbnailClips: [ScannedVideo] = []
  var activePreviewThumbnailCount = 0
  var maxConcurrentPreviewThumbnails = SystemPerformanceProfile.current().recommendedThumbnailConcurrency
  var previewThumbnailTasks: [UUID: Task<Void, Never>] = [:]
  var sourceBookmarkDataByID: [String: Data] = [:]
  var grantedSourceURLsByID: [String: URL] = [:]
  var activeAccessURLsByPath: [String: URL] = [:]
  private var scanGeneration = 0

  var cameraLabelSuggestions: [String] {
    Array(Set(IngestCameraCardMetadata.defaults + Self.loadCameraLabelHistory() + [cameraCardMetadata.cameraLabel]))
      .filter { !$0.isEmpty }
      .sorted()
  }

  struct SourceAccessGrant {
    var url: URL
    var needsBookmarkRefresh: Bool
  }

  init() {
    sourceBookmarkDataByID = Self.loadRememberedSourceBookmarks()
    recentManualSources = Self.loadRememberedManualSourcePaths().map { path in
      let url = URL(fileURLWithPath: path)
      var option = VolumeSourceService().manualSource(for: url)
      option.bookmarkData = sourceBookmarkDataByID[option.id]
      return option
    }
    ingestPreviewThumbnails.cleanCache(destinationRoot: nil)
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    projectName = "\(formatter.string(from: Date())) Video Ingest"
    updateWindowCleanupDestination()
    refreshSources()
  }

  /// Actionable message when the project or shoot name is unsafe; nil when valid.
  var nameValidationError: String? {
    do {
      _ = try SafeFilename.validatedComponent(projectName, label: "Project name")
      if !shootName.trimmingCharacters(in: .whitespaces).isEmpty {
        _ = try SafeFilename.validatedComponent(shootName, label: "Shoot name")
      }
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  /// Message when the chosen destination is on the source card (or inside the
  /// source folder); nil when the destination is safe. Start Ingest stays
  /// disabled while this is set.
  var destinationConflictError: String? {
    guard let sourceURL, let destinationURL else { return nil }
    return SourceDestinationGuard.conflict(
      source: sourceURL,
      destination: destinationURL,
      sourceLooksLikeCard: detectedCardType != .generic
    )?.localizedDescription
  }

  var finalOutputURL: URL? {
    guard let destinationURL, nameValidationError == nil, destinationConflictError == nil,
      let name = try? SafeFilename.validatedComponent(projectName)
    else { return nil }
    var url = destinationURL.appendingPathComponent(name, isDirectory: true)
    if !shootName.trimmingCharacters(in: .whitespaces).isEmpty,
      let shoot = try? SafeFilename.validatedComponent(shootName)
    {
      url.appendPathComponent(shoot, isDirectory: true)
    }
    return url
  }

  /// Checks the configured backup folders against the source, the destination
  /// and the free space, before any copying starts.
  func refreshBackupIssues(settings: AppSettings) {
    var blocking: String?
    var warnings: [String] = []
    let roles = IngestService.configuredBackupRoles(for: settings)
    var folders: [(label: String, url: URL)] = []
    for role in DestinationRole.allCases where roles.contains(role) {
      let path = role == .backup1 ? settings.backupDestination1Path : settings.backupDestination2Path
      let bookmark = role == .backup1
        ? settings.backupDestination1BookmarkBase64 : settings.backupDestination2BookmarkBase64
      guard !path.isEmpty else {
        warnings.append("\(role.label) is turned on, but no folder is chosen.")
        continue
      }
      guard let url = StoragePreferences.backupURL(path: path, bookmarkBase64: bookmark, mountIfNeeded: false),
        FileManager.default.fileExists(atPath: url.path)
      else {
        warnings.append("\(role.label) is not connected.")
        continue
      }
      folders.append((role.label, url))
    }

    func volumePath(_ url: URL) -> String? {
      (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume?.standardizedFileURL.path
    }
    let destinationVolume = destinationURL.flatMap(volumePath)
    var copiesByVolume: [String: Int] = destinationVolume.map { [$0: 1] } ?? [:]
    for folder in folders {
      if let sourceURL,
        SourceDestinationGuard.conflict(
          source: sourceURL, destination: folder.url, sourceLooksLikeCard: detectedCardType != .generic) != nil {
        blocking = blocking
          ?? "\(folder.label) is on the source card. Choose a folder on a different drive so nothing is ever written to the card."
      }
      guard let volume = volumePath(folder.url) else { continue }
      if copiesByVolume[volume] != nil {
        warnings.append("\(folder.label) is on the same drive as another copy, so it does not protect you if that drive fails.")
      }
      copiesByVolume[volume, default: 0] += 1
      let required = totalCopySize * Int64(copiesByVolume[volume] ?? 1)
      if VolumeCapacity.preflightStatus(
        requiredBytes: required, availableBytes: VolumeCapacity.availableCapacity(for: folder.url)) == .insufficient {
        warnings.append("\(folder.label) does not have enough free space for the selected clips.")
      }
    }
    backupBlockingIssue = blocking
    backupWarnings = warnings
  }

  private func updateWindowCleanupDestination() {
    windowPreviewCleanup.update(destinationRoot: finalOutputURL)
  }

  func chooseDestination() {
    guard let url = pickFolder(canCreateDirectories: true) else { return }
    destinationURL = url
    retainAccess(to: url)
    error = nil
    updateFreeSpace()
    queueInitialPreviewThumbnails()
  }

  func chooseBackup1(settings: AppSettings) {
    guard let url = pickFolder(canCreateDirectories: true) else { return }
    settings.backupDestination1Path = url.path
    // Never overwrite a stored bookmark with a failed creation.
    if let bookmark = (try? bookmarks.bookmark(for: url))?.base64EncodedString() {
      settings.backupDestination1BookmarkBase64 = bookmark
    }
  }

  func chooseBackup2(settings: AppSettings) {
    guard let url = pickFolder(canCreateDirectories: true) else { return }
    settings.backupDestination2Path = url.path
    if let bookmark = (try? bookmarks.bookmark(for: url))?.base64EncodedString() {
      settings.backupDestination2BookmarkBase64 = bookmark
    }
  }

  func pickFolder(canCreateDirectories: Bool) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = canCreateDirectories
    return panel.runModal() == .OK ? panel.url : nil
  }

  func detectSonyCard() {
    guard let sourceURL else { return }
    detectedCardType = scanner.detectCardType(source: sourceURL)
  }

  func scan(settings: AppSettings) {
    guard let sourceURL else { return }
    scanGeneration += 1
    let generation = scanGeneration
    detectSonyCard()
    cancelPreviewThumbnailWork()
    maxConcurrentPreviewThumbnails = settings.performanceTuning().ingestPreviewThumbnailConcurrency
    ingestPreviewThumbnails.cleanCache(destinationRoot: finalOutputURL)
    queuedPreviewThumbnailIDs.removeAll()
    pendingPreviewThumbnailClips.removeAll()
    activePreviewThumbnailCount = 0
    isScanning = true
    error = nil
    videos = []
    sessions = []
    leftovers = nil
    isCheckingLeftovers = false
    // Rescan rebuilds sessions; drop stale new-only selection until Preflight refreshes.
    // Keep prefersNewOnlySelection so a subsequent Preflight run re-applies New-only.

    let includeProxyFiles = settings.includeProxyFiles
    Task { [weak self] in
      let scanStart = Date()
      do {
        let scannedVideos = try await Task.detached(priority: .userInitiated) {
          try SourceScanner().scan(source: sourceURL, includeProxyFiles: includeProxyFiles)
        }.value
        guard let self, self.scanGeneration == generation, self.sourceURL == sourceURL else { return }
        self.videos = scannedVideos
        PerformanceLogger.shared.scan(duration: Date().timeIntervalSince(scanStart), fileCount: scannedVideos.count)
        self.sessions = self.buildSessions(from: scannedVideos, source: sourceURL)
        self.updateFreeSpace()
        self.queueInitialPreviewThumbnails()
      } catch {
        guard let self, self.scanGeneration == generation, self.sourceURL == sourceURL else { return }
        self.error = error.localizedDescription
      }
      guard let self, self.scanGeneration == generation, self.sourceURL == sourceURL else { return }
      self.isScanning = false
      guard self.error == nil else { return }

      // The clips are already on screen; look for everything else afterwards.
      self.isCheckingLeftovers = true
      let videos = self.videos
      let leftovers = await Task.detached(priority: .userInitiated) {
        SourceScanner().leftovers(source: sourceURL, excluding: videos)
      }.value
      guard self.scanGeneration == generation, self.sourceURL == sourceURL else { return }
      self.leftovers = leftovers
      self.isCheckingLeftovers = false
    }
  }

  func createProjectFolder() {
    guard let url = finalOutputURL else { return }
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func revealDestination() {
    guard let url = finalOutputURL ?? destinationURL else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  func start(settings: AppSettings) async -> ClipVaultProject? {
    // A second click must not start a second copy of the same card.
    guard !isIngesting else { return nil }
    guard let source = sourceURL, let destination = destinationURL else { return nil }
    error = nil
    if let nameError = nameValidationError {
      error = nameError
      return nil
    }
    if let conflict = destinationConflictError {
      error = conflict
      return nil
    }
    refreshBackupIssues(settings: settings)
    if let backupBlockingIssue {
      error = backupBlockingIssue
      return nil
    }
    guard hasSufficientDestinationCapacity else {
      error = destinationCapacityMessage
        ?? "The destination does not have enough free space for the selected clips."
      return nil
    }
    isIngesting = true
    canceledSummary = nil
    defer { isIngesting = false }
    do {
      let project = try await ingestService.ingest(
        name: projectName,
        shootName: shootName,
        source: source,
        destination: destination,
        videos: selectedVideos,
        bookmarks: (try? bookmarks.bookmark(for: source), try? bookmarks.bookmark(for: destination)),
        settings: settings,
        cameraCardMetadata: cameraCardMetadata,
        leftovers: leftoverSummary,
        extraFiles: otherFilesToCopy.map { ExtraFile(sourceRelativePath: $0.relativePath, size: $0.size) }
      ) { self.progress = $0 }
      Self.rememberCameraLabel(cameraCardMetadata.cameraLabel)
      if project.ingestStatus == .complete,
        settings.sourcePreviewCleanupPolicy == .afterSuccessfulIngest {
        ingestPreviewThumbnails.cleanCache(destinationRoot: finalOutputURL)
      }
      if project.ingestStatus == .canceled {
        canceledSummary = "Ingest canceled safely. Open the partial project to resume it."
      }
      return project
    } catch is CancellationError {
      canceledSummary = "Ingest canceled. \(progress.currentIndex) of \(progress.totalCount) files copied."
      return nil
    } catch {
      self.error = StorageRecovery.message(for: error, operation: .ingest)
      return nil
    }
  }

  private static let cameraLabelHistoryKey = "cameraLabelHistory"

  private static func loadCameraLabelHistory() -> [String] {
    UserDefaults.standard.stringArray(forKey: cameraLabelHistoryKey) ?? []
  }

  private static func rememberCameraLabel(_ label: String) {
    let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    let values = ([clean] + loadCameraLabelHistory().filter { $0.caseInsensitiveCompare(clean) != .orderedSame })
    UserDefaults.standard.set(Array(values.prefix(12)), forKey: Self.cameraLabelHistoryKey)
  }

  var selectedSessions: [IngestSession] { sessions.filter(\.selected) }

  var selectedVideos: [SourceVideo] {
    let selectedIDs = Set(sessions.flatMap { $0.selectedClips.map(\.id) })
    return videos.filter { selectedIDs.contains($0.id) }
  }

  /// Everything on the source that the current selection leaves behind.
  var leftoverSummary: LeftoverSummary {
    let selectedIDs = Set(selectedVideos.map(\.id))
    let scan = AppSettings.copiesOtherFiles ? leftovers?.withoutCopiedFiles : leftovers
    return LeftoverSummary(scan: scan, unselected: videos.filter { !selectedIDs.contains($0.id) })
  }

  /// Other files to copy with the clips; empty unless the option is on.
  var otherFilesToCopy: [LeftoverFile] {
    AppSettings.copiesOtherFiles ? leftovers?.filesToCopy ?? [] : []
  }

  var totalCopySize: Int64 {
    selectedTotalSize + otherFilesToCopy.reduce(0) { $0 + $1.size }
  }

  var hasAnythingToCopy: Bool { !selectedVideos.isEmpty || !otherFilesToCopy.isEmpty }

  var selectedTotalSize: Int64 { sessions.reduce(0) { $0 + $1.selectedSize } }
  var selectedClipCount: Int { sessions.reduce(0) { $0 + $1.selectedClipCount } }

  var destinationCapacityStatus: VolumeCapacity.PreflightStatus {
    VolumeCapacity.preflightStatus(
      requiredBytes: totalCopySize,
      availableBytes: destinationFreeSpace
    )
  }

  var hasSufficientDestinationCapacity: Bool {
    destinationCapacityStatus != .insufficient
  }

  var destinationCapacityMessage: String? {
    guard destinationURL != nil, totalCopySize > 0 else { return nil }
    switch destinationCapacityStatus {
    case .unknown:
      return "Free space could not be confirmed for this destination. Keep the drive or network share connected during ingest."
    case .sufficient:
      return nil
    case .lowAfterIngest:
      guard let destinationFreeSpace else { return nil }
      let remaining = max(0, destinationFreeSpace - totalCopySize)
      return "Low space warning: about \(FileSizeFormatterUtil.string(remaining)) will remain after this ingest."
    case .insufficient:
      guard let destinationFreeSpace else { return nil }
      let additional = max(0, totalCopySize - destinationFreeSpace)
      return "Not enough destination space. Free at least \(FileSizeFormatterUtil.string(additional)) more, choose another destination, or select fewer clips."
    }
  }

  var statusMessage: String {
    if let error { return error }
    if let canceledSummary { return canceledSummary }
    if sourceURL == nil { return "No source selected" }
    if isScanning { return "Scanning source…" }
    if destinationURL == nil { return "Destination not selected" }
    if hasAnythingToCopy { return "Ready to ingest" }
    if sessions.isEmpty { return "No sessions scanned" }
    if selectedVideos.isEmpty { return "Nothing selected" }
    return "Ready to ingest"
  }

  deinit {
    for task in previewThumbnailTasks.values { task.cancel() }
    windowPreviewCleanup.cleanIfNeeded()
    for url in activeAccessURLsByPath.values { url.stopAccessingSecurityScopedResource() }
  }
}
