import AppKit
import SwiftUI

struct LibraryView: View {
  @EnvironmentObject var settings: AppSettings
  @StateObject var viewModel: LibraryViewModel
  let openProject: (ClipVaultProject) -> Void
  let goHome: () -> Void
  @AppStorage(ViewMode.storageKey) private var viewModeRaw = ViewMode.simple.rawValue
  @AppStorage("libraryShowsViewer") private var showsViewer = false
  @State private var newFolder = ""
  @State private var showingSuggestions = false
  @State private var showingBestClips = false
  @State private var showingAssistants = false
  @State private var showingTakes = false
  @State private var showingSettings = false
  @State private var showingPreview = false
  @State private var showingBatchMetadata = false
  @State private var showingNewTagPrompt = false
  @State private var newTagName = ""
  @State private var showingAliasPrompt = false
  @State private var aliasFolderName = ""

  var body: some View {
    VStack(spacing: 0) {
      header
      if !isSimple { fullControls }
      Divider().overlay(Color.brandLine)
      content
    }
    .background(Color.brandPage)
    .toolbar { projectToolbar }
    .onAppear {
      if isSimple { showAllClips() }
      viewModel.checkPicturesAfterIngestIfNeeded()
    }
    .onChange(of: viewModeRaw) { if isSimple { showAllClips() } }
    .sheet(isPresented: $showingSuggestions) { SuggestedRatingsView(vm: viewModel) }
    .sheet(isPresented: $showingBestClips) { BestClipsView(vm: viewModel) }
    .sheet(isPresented: $showingTakes) { SimilarTakesView(vm: viewModel) }
    .sheet(isPresented: $showingAssistants) { AssistantsView(vm: viewModel) }
    .sheet(isPresented: $showingSettings) { SettingsSheet { showingSettings = false } }
    .sheet(isPresented: $showingBatchMetadata) { BatchMetadataView(vm: viewModel) }
    .alert("New Tag", isPresented: $showingNewTagPrompt) {
      TextField("Tag name", text: $newTagName)
      Button("Add to Selection") {
        viewModel.addProductionTagToSelection(newTagName)
        newTagName = ""
      }
      Button("Cancel", role: .cancel) { newTagName = "" }
    } message: {
      Text("Adds this tag to every selected clip.")
    }
    .alert("Create Aliases", isPresented: $showingAliasPrompt) {
      TextField("Alias folder name", text: $aliasFolderName)
      Button("Create") {
        viewModel.createAliases(named: aliasFolderName)
        aliasFolderName = ""
      }
      Button("Cancel", role: .cancel) { aliasFolderName = "" }
    } message: {
      Text("Creates links in this project’s Aliases folder. Original copied media is never moved, deleted, or overwritten.")
    }
    .sheet(isPresented: $showingPreview) {
      PlayerPreviewView(
        library: viewModel,
        onClose: {
          viewModel.closePreview()
          showingPreview = false
        }
      )
    }
    .modifier(LibraryNotificationHandler(
      viewModel: viewModel, showingPreview: $showingPreview, playsInWindow: isSimple || showsViewer))
  }

  /// The three minimum widths have to fit in the window's own minimum (1100),
  /// or Full view is cut off at both sides.
  private var content: some View {
    HSplitView {
      if !isSimple {
        SidebarView(vm: viewModel, newFolder: $newFolder)
          .frame(minWidth: 200, idealWidth: 220, maxWidth: 260)
      }
      VStack(spacing: 0) {
        if let operationError = viewModel.operationError {
          operationErrorBanner(operationError)
        }
        if viewModel.project.ingestStatus != .complete {
          partialBanner
        } else if viewModel.backupsNeedingRetry > 0 || viewModel.isRetryingBackups {
          backupBanner
        }
        if let message = viewModel.leftoverWarning {
          leftoverBanner(message)
        }
        if let progress = viewModel.exportProgress {
          exportBanner(progress)
        }
        if let summary = viewModel.exportSummary {
          exportSummaryBanner(summary)
        }
        if let summary = viewModel.aliasSummary {
          aliasSummaryBanner(summary)
        }
        if isSimple || showsViewer {
          ReviewView(vm: viewModel, isSimple: isSimple)
            .background(KeyboardShortcutCatcher { _ in false }.frame(width: 0, height: 0))
            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ClipGridView(vm: viewModel)
            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .frame(minWidth: 560, maxWidth: .infinity)
      if !isSimple, viewModel.inspectorVisible {
        ClipInspectorView(clip: viewModel.selectedClip, vm: viewModel)
          .frame(minWidth: 320, idealWidth: 340, maxWidth: 390)
      }
    }
  }

  private var isSimple: Bool { viewModeRaw != ViewMode.full.rawValue }

  /// Simple view has no filter controls, so it must not hide clips behind one.
  private func showAllClips() {
    viewModel.filter = "All Clips"
    viewModel.clearMultiSelection()
  }

  private var header: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 1) {
        Text(viewModel.project.name).font(.system(size: 17, weight: .bold)).lineLimit(1)
        Text(viewModel.project.createdAt.formatted(date: .complete, time: .omitted))
          .font(.callout)
          .foregroundStyle(Color.brandMuted)
          .lineLimit(1)
      }
      .foregroundStyle(Color.brandInk)
      .frame(minWidth: 130, alignment: .leading)
      LibrarySearchField(vm: viewModel).frame(minWidth: 120, maxWidth: 380)
      if viewModel.isAnalyzing {
        ProgressView().controlSize(.small).help("Checking clips…")
      }
      Spacer(minLength: 0)
      if !isSimple {
        BrandSegmented(
          label: "Layout", options: [.init(value: false, title: "Grid"), .init(value: true, title: "Viewer")],
          selection: $showsViewer)
      }
      Group {
        Button("Best Clips") { showingBestClips = true }
        Button("Similar Takes") { showingTakes = true }
        Button("Suggested Ratings") { showingSuggestions = true }
      }
      .buttonStyle(.brandSecondary)
      .fixedSize()
      ViewModePicker()
    }
    .padding(.horizontal, isSimple ? 32 : 18)
    .padding(.vertical, 11)
  }

  /// The same items in both views. macOS rebuilds the whole toolbar when its
  /// items change, which made switching views visibly slow, so controls that
  /// only Full view has belong in `fullControls`.
  @ToolbarContentBuilder
  private var projectToolbar: some ToolbarContent {
    ToolbarItemGroup {
      Button { goHome() } label: { Label("Home", systemImage: "house") }
        .help("Close this project and return to all projects")
        .disabled(viewModel.isCopying || viewModel.exportProgress != nil)
      Button { NewIngestWindowManager.shared.open(settings: settings, openProject: openProject) } label: {
        Label("Copy a Card", systemImage: "sdcard")
      }
      .help("Copy a card into a new project")
    }
    ToolbarItemGroup {
      Button("Export Keeps…") { viewModel.copyToEditFolder(.keeps) }
        .disabled(viewModel.exportProgress != nil)
    }
  }

  private var fullControls: some View {
    HStack(spacing: 8) {
      BrandMenu(title: "Show: \(viewModel.filter)") {
        Picker("Show", selection: $viewModel.filter) {
          ForEach(["All Clips"] + viewModel.smartFolders, id: \.self) { filter in
            Text(filter).tag(filter)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      .help("Show only some clips")

      BrandMenu(title: "Sort: \(viewModel.sortOption.rawValue)") {
        Picker("Sort", selection: $viewModel.sortOption) {
          ForEach(ClipSortOption.allCases) { option in
            Text(option.rawValue).tag(option)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      .help("Sort clips by")

      iconButton(viewModel.sortAscending ? "Ascending" : "Descending",
                 viewModel.sortAscending ? "arrow.up" : "arrow.down") { viewModel.sortAscending.toggle() }

      if !showsViewer {
        Slider(value: $viewModel.thumbnailSize, in: 140...340) { Text("Thumbnail Size") }
          .labelsHidden()
          .frame(width: 110)
          .help("Thumbnail size")
      }

      Spacer(minLength: 0)

      batchMenu
      exportMenu
      iconButton("Undo Last Move", "arrow.uturn.backward") { viewModel.undoMove() }
        .disabled(viewModel.mover.lastMove == nil)
      iconButton("Open Library Folder", "folder") { viewModel.revealProject() }
      iconButton("Reveal Clip in Finder", "arrow.up.forward.app") { viewModel.reveal() }
        .disabled(viewModel.selectedClip == nil)
      iconButton("AI and Assistants", "sparkles") { showingAssistants = true }
      iconButton("Settings", "gearshape") { showingSettings = true }
      iconButton(viewModel.inspectorVisible ? "Hide Inspector" : "Show Inspector", "sidebar.right") {
        viewModel.inspectorVisible.toggle()
      }
    }
    .buttonStyle(.brandCompact)
    .tint(Color.brandText)
    .padding(.horizontal, 18)
    .padding(.bottom, 10)
  }

  private func iconButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Label(title, systemImage: icon).labelStyle(.iconOnly).frame(width: 16, height: 16) }
      .help(title)
  }

  private var batchMenu: some View {
    BrandMenu(title: "Batch") {
      Button("Select All Visible (⌘A)") { viewModel.selectAllVisible() }
      Button("Clear Multi-Selection (Esc)") { viewModel.clearMultiSelection() }
      Divider()
      Button("Mark Selected as Keep") { viewModel.setStatus(.keep) }
      Button("Mark Selected as Maybe") { viewModel.setStatus(.maybe) }
      Button("Mark Selected as Reject") { viewModel.setStatus(.reject) }
      Button("Clear Rating") { viewModel.setStatus(.unrated) }
      Menu("Set Rating") {
        ForEach([5, 4, 3, 2, 1, 0], id: \.self) { value in
          Button(value == 0 ? "0 — Unrated" : "\(value) \(String(repeating: "★", count: value))") {
            viewModel.setRating(value)
          }
        }
      }
      Divider()
      Menu("Add Tag") {
        ForEach(viewModel.productionTags, id: \.self) { tag in
          Button(tag) { viewModel.addProductionTagToSelection(tag) }
        }
        Divider()
        Button("New Tag…") { showingNewTagPrompt = true }
      }
      Menu("Remove Tag") {
        ForEach(viewModel.productionTagsInSelection, id: \.self) { tag in
          Button(tag) { viewModel.removeProductionTagFromSelection(tag) }
        }
      }
      Menu("Move to Folder") {
        ForEach(viewModel.project.customFolders, id: \.self) { folder in
          Button(folder) { viewModel.moveSelected(to: folder) }
        }
      }
      Button("Batch Edit Metadata…") { showingBatchMetadata = true }
      Button("Create Aliases…") { showingAliasPrompt = true }
      Button("Reveal Aliases in Finder") { viewModel.revealAliases() }
      Divider()
      Button("Copy Filenames to Clipboard") { viewModel.copySelectedFilenames() }
      Button("Reveal Selected in Finder") { viewModel.reveal() }
      Divider()
      Button("Generate Missing Thumbnails") { viewModel.generateMissingThumbnails() }
      Button("Regenerate Thumbnail for This Clip") { viewModel.regenerateThumbnailForSelectedClip() }
      Button("Regenerate Thumbnails for Selected Clips") { viewModel.regenerateThumbnailsForSelectedClips() }
      Divider()
      Button("Find Duplicate Candidates") { viewModel.findDuplicateCandidates() }
      Button("Apply Suggested Ratings to Unrated Clips") { viewModel.applySuggestedRatingsToUnrated() }
    }
  }

  private var exportMenu: some View {
    BrandMenu(title: "Export") {
      Button("Copy Keeps to Edit Folder…") { viewModel.copyToEditFolder(.keeps) }
      Button("Copy Keep + Maybe to Edit Folder…") { viewModel.copyToEditFolder(.keepsAndMaybes) }
      Button("Copy 4–5 Star Clips to Edit Folder…") { viewModel.copyToEditFolder(.fourPlusStars) }
      Button("Copy Selected Clips to Folder…") { viewModel.copyToEditFolder(.selected) }
      Divider()
      Button("Export Clip Report CSV") { viewModel.exportClipReport(.allClips) }
      Button("Export Keep List CSV") { viewModel.exportClipReport(.keeps) }
      Button("Export Reject List CSV") { viewModel.exportClipReport(.rejects) }
      Button("Export Verification Report CSV") { viewModel.exportClipReport(.verification) }
      Button("Export Analysis Report CSV") { viewModel.exportClipReport(.analysis) }
      Button("Export Project Metadata JSON") { viewModel.exportProjectMetadata() }
      Divider()
      Button("Analyze Locally") { viewModel.analyzeLocally() }
      Divider()
      Button("Reveal an Edit Folder in Finder…") { EditFolderHandoff.chooseFolderAndHandOff(to: nil) }
      Button("Reveal Edit Folder + Open DaVinci Resolve…") {
        EditFolderHandoff.chooseFolderAndHandOff(to: "com.blackmagic-design.DaVinciResolve")
      }
      Button("Reveal Edit Folder + Open Final Cut Pro…") {
        EditFolderHandoff.chooseFolderAndHandOff(to: "com.apple.FinalCut")
      }
    }
  }

  private func exportBanner(_ progress: ClipExportProgress) -> some View {
    HStack(spacing: 12) {
      ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
        .frame(maxWidth: 260)
      Text("Copying \(progress.completed + 1) of \(progress.total)\(progress.currentFilename.isEmpty ? "" : " — \(progress.currentFilename)")")
        .font(.caption)
        .lineLimit(1)
      Spacer()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .buttonStyle(.brandCompact)
    .background(Color.brandPale)
  }

  private func exportSummaryBanner(_ summary: ClipExportSummary) -> some View {
    HStack(spacing: 12) {
      Label(summary.message, systemImage: summary.failedCount == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(summary.failedCount == 0 ? Color.brandGood : .brandWarning)
        .lineLimit(2)
      Spacer()
      Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([summary.destination]) }
      Button("Dismiss") { viewModel.exportSummary = nil }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .buttonStyle(.brandCompact)
    .background((summary.failedCount == 0 ? Color.brandGood : .brandWarning).opacity(0.10))
  }

  private func leftoverBanner(_ message: String) -> some View {
    HStack(spacing: 12) {
      Label(message, systemImage: "sdcard")
        .font(.caption)
        .foregroundStyle(Color.brandWarning)
        .lineLimit(3)
      Spacer()
      Button("Dismiss") { viewModel.acknowledgeLeftovers() }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .buttonStyle(.brandCompact)
    .background(Color.brandWarning.opacity(0.10))
  }

  private func aliasSummaryBanner(_ summary: AliasCreationSummary) -> some View {
    HStack(spacing: 12) {
      Label(summary.message, systemImage: summary.failedCount == 0 ? "link.circle.fill" : "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(summary.failedCount == 0 ? Color.brandText : Color.brandWarning)
        .lineLimit(2)
      Spacer()
      Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([summary.aliasesFolder]) }
      Button("Dismiss") { viewModel.aliasSummary = nil }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .buttonStyle(.brandCompact)
    .background(Color.brandPale)
  }

  private func operationErrorBanner(_ message: String) -> some View {
    HStack(spacing: 12) {
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(Color.brandDanger)
        .lineLimit(3)
      Spacer()
      if viewModel.canRetryProjectSave {
        Button("Retry Project Save") { viewModel.retryProjectSave() }
      }
      if !viewModel.canRetryProjectSave {
        Button("Dismiss") { viewModel.dismissOperationError() }
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .buttonStyle(.brandCompact)
    .background(Color.brandDanger.opacity(0.10))
  }

  private var backupBanner: some View {
    HStack(spacing: 12) {
      Label(
        "\(viewModel.backupsNeedingRetry) file\(viewModel.backupsNeedingRetry == 1 ? "" : "s") missing a verified backup copy.",
        systemImage: "exclamationmark.triangle.fill"
      )
      .foregroundStyle(Color.brandWarning)
      Spacer()
      if viewModel.isRetryingBackups { copyStatus }
      Button("Retry Backups") { viewModel.retryBackups() }
        .buttonStyle(.brandCompactPrimary)
        .disabled(viewModel.isRetryingBackups)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .buttonStyle(.brandCompact)
    .background(Color.brandWarning.opacity(0.12))
  }

  @ViewBuilder private var copyStatus: some View {
    if let progress = viewModel.copyProgress {
      ProgressView(value: progress.fileFraction)
        .frame(width: 120)
      Text("\(progress.message): \(progress.currentFilename)")
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.middle)
    } else {
      ProgressView()
        .controlSize(.small)
    }
    Button("Stop") { viewModel.stopCopying() }
  }

  private var partialMessage: String {
    let project = viewModel.project
    var text = "Partial ingest — \(project.copiedClipCount) of \(project.totalSelectedClips) clips copied"
    if !project.extraFiles.isEmpty {
      let copied = project.extraFiles.count - project.unverifiedExtraFiles.count
      text += ", \(copied) of \(project.extraFiles.count) other files copied"
    }
    return text + "."
  }

  private var partialBanner: some View {
    HStack(spacing: 12) {
      Label(
        partialMessage,
        systemImage: "exclamationmark.triangle.fill"
      )
      .foregroundStyle(Color.brandWarning)
      Spacer()
      if viewModel.isResumingIngest { copyStatus }
      Button("Resume Ingest") { viewModel.resumeIngest() }
        .buttonStyle(.brandCompactPrimary)
        .disabled(viewModel.isResumingIngest)
      Button("Reveal Project Folder") { viewModel.revealProject() }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .buttonStyle(.brandCompact)
    .background(Color.brandWarning.opacity(0.12))
  }
}

private enum EditFolderHandoff {
  @MainActor
  static func chooseFolderAndHandOff(to applicationIdentifier: String?) {
    let panel = NSOpenPanel()
    panel.title = "Choose Edit Folder"
    panel.message = "Choose the folder \(AppBrand.appName) should reveal for your editing application."
    panel.prompt = applicationIdentifier == nil ? "Reveal" : "Reveal and Open App"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let folder = panel.url else { return }

    NSWorkspace.shared.activateFileViewerSelecting([folder])
    guard let applicationIdentifier else { return }
    guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: applicationIdentifier) else {
      showAlert(title: "Editor not found", message: "Install the selected editor, then try the handoff again.")
      return
    }

    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration) { _, error in
      guard let error else { return }
      DispatchQueue.main.async {
        showAlert(title: "Could not open editor", message: error.localizedDescription)
      }
    }
  }

  @MainActor
  private static func showAlert(title: String, message: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.runModal()
  }
}

private struct LibraryNotificationHandler: ViewModifier {
  @ObservedObject var viewModel: LibraryViewModel
  @Binding var showingPreview: Bool
  var playsInWindow = false
  @State private var host = HostWindow()

  /// Menu commands are broadcast to every library, so only the window the user
  /// is working in may act on them.
  private func inThisWindow(_ action: () -> Void) {
    if host.isActive { action() }
  }

  func body(content: Content) -> some View {
    content
      .background(HostWindowReader(host: host))
      .onChange(of: viewModel.previewClip) { _, clip in showingPreview = clip != nil }
      .onReceive(NotificationCenter.default.publisher(for: .clipKeep)) { _ in inThisWindow { viewModel.setRating(5) } }
      .onReceive(NotificationCenter.default.publisher(for: .clipMaybe)) { _ in inThisWindow { viewModel.setRating(3) } }
      .onReceive(NotificationCenter.default.publisher(for: .clipReject)) { _ in inThisWindow { viewModel.setRating(1) } }
      .onReceive(NotificationCenter.default.publisher(for: .clipUnrated)) { _ in inThisWindow { viewModel.setRating(0) } }
      .onReceive(NotificationCenter.default.publisher(for: .clipRating2)) { _ in inThisWindow { viewModel.setRating(2) } }
      .onReceive(NotificationCenter.default.publisher(for: .clipRating4)) { _ in inThisWindow { viewModel.setRating(4) } }
      .onReceive(NotificationCenter.default.publisher(for: .clipReveal)) { _ in inThisWindow { viewModel.reveal() } }
      .onReceive(NotificationCenter.default.publisher(for: .clipPreview)) { _ in
        guard host.isActive, !showingPreview else { return }
        if playsInWindow {
          viewModel.playToggle += 1
          return
        }
        viewModel.previewSelected()
        showingPreview = viewModel.selectedClip != nil
      }
      .onReceive(NotificationCenter.default.publisher(for: .clipNext)) { _ in inThisWindow { viewModel.selectNext() } }
      .onReceive(NotificationCenter.default.publisher(for: .clipPrevious)) { _ in inThisWindow { viewModel.selectPrevious() } }
      .onReceive(NotificationCenter.default.publisher(for: .clipClosePreview)) { _ in
        inThisWindow {
          viewModel.closePreview()
          showingPreview = false
        }
      }
  }
}

private final class HostWindow {
  weak var window: NSWindow?

  /// True when this window, or a sheet attached to it, has keyboard focus.
  var isActive: Bool {
    guard let window, let key = NSApp.keyWindow else { return false }
    return key === window || key === window.attachedSheet
  }
}

private struct HostWindowReader: NSViewRepresentable {
  let host: HostWindow

  final class ReaderView: NSView {
    var host: HostWindow?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      host?.window = window
    }
  }

  func makeNSView(context: Context) -> ReaderView {
    let view = ReaderView()
    view.host = host
    return view
  }

  func updateNSView(_ nsView: ReaderView, context: Context) {}
}
