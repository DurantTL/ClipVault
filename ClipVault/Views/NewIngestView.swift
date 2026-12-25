import AppKit
import SwiftUI

struct NewIngestView: View {
  @EnvironmentObject var settings: AppSettings
  @Environment(\.dismiss) var dismiss
  @AppStorage(ViewMode.storageKey) private var viewModeRaw = ViewMode.simple.rawValue
  @StateObject var vm = NewIngestViewModel()
  /// Set when a Simple copy ends, so its result is shown before moving on.
  @State private var finished: ClipVaultProject?
  @StateObject private var preflight = PreflightMediaCheckViewModel()
  let openProject: (ClipVaultProject) -> Void
  var onClose: (() -> Void)? = nil

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Copy a card").font(.system(size: 17, weight: .bold)).foregroundStyle(Color.brandInk)
        Spacer()
        if finished == nil { ViewModePicker() }
      }
      .padding(.horizontal, 24)
      .frame(height: 58)
      Divider().overlay(Color.brandLine)
      if isSimple || finished != nil {
        SimpleIngestView(
          vm: vm, canStart: canStart, finished: finished, start: startIngest, close: cancelAndClose,
          openFinished: openFinished, copyAnother: copyAnother, warnings: { simpleWarnings })
      } else {
        HStack(spacing: 0) {
          sourceSidebar
          Divider()
          sessionReview
          Divider()
          ingestPanel
        }
      }
    }
    .frame(minWidth: 1150, idealWidth: 1250, minHeight: 740, idealHeight: 820)
    .background(Color.brandPage)
    .onAppear {
      vm.refreshSources()
      vm.refreshBackupIssues(settings: settings)
    }
    .onChange(of: backupCheckInputs) { _ in
      vm.refreshBackupIssues(settings: settings)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      vm.refreshSources()
      vm.refreshBackupIssues(settings: settings)
    }
    .onChange(of: vm.selectedSourceID) { _ in
      preflight.reset()
    }
    .onChange(of: vm.destinationURL?.standardizedFileURL.path) { _ in
      preflight.reset()
    }
  }

  private var isSimple: Bool { viewModeRaw != ViewMode.full.rawValue }

  private var sourceSidebar: some View {
    VStack(alignment: .leading, spacing: 12) {
      AppHeaderView(subtitle: "Copy and verify", logoSize: 48)
      HStack {
        Text("Sources")
          .font(.title3.bold())
        Spacer()
        Button("Refresh", systemImage: "arrow.clockwise") { vm.refreshSources() }
          .labelStyle(.iconOnly)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          sourceSection("Detected Cards", kinds: [.removableCard])
          sourceSection("External Drives", kinds: [.externalDrive, .internalDrive])
          sourceSection("Cloud / Synced Drives", kinds: [.cloudDrive])
          sourceSection("Network Volumes", kinds: [.networkVolume])
          sourceSection("Other Folders", kinds: [.folder, .unknown], includeManual: true)
        }
      }
      Button("Add Source", systemImage: "plus") { vm.chooseSource(settings: settings) }
        .buttonStyle(.brandSecondary)
      Text(vm.sourceURL?.path ?? "No source selected")
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(3)
      Label(
        vm.detectedCardType.summary,
        systemImage: vm.detectedCardType == .generic ? "folder" : "checkmark.seal.fill"
      )
      .font(.caption)
      .foregroundStyle(vm.detectedCardType == .generic ? Color.secondary : Color.green)
    }
    .padding(18)
    .frame(width: 230)
  }

  private func sourceSection(
    _ title: String,
    kinds: [SourceVolumeKind],
    includeManual: Bool = false
  ) -> some View {
    let options = vm.sourceOptions.filter { kinds.contains($0.volumeKind) }
      + (includeManual ? vm.recentManualSources : [])
    return VStack(alignment: .leading, spacing: 7) {
      Text(title)
        .font(.caption.bold())
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
      if options.isEmpty {
        Text(title == "Detected Cards" ? "No cards detected" : "None mounted")
          .font(.caption)
          .foregroundStyle(.tertiary)
          .padding(.vertical, 2)
      } else {
        ForEach(options) { option in
          SourceVolumeCard(
            option: option,
            isSelected: vm.selectedSourceID == option.id,
            onSelect: { vm.selectDetectedSource(option, settings: settings) }
          )
        }
      }
    }
  }

  private var sessionReview: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 10) {
        Text("Detected Sessions")
          .font(.brand(26))
          .foregroundStyle(Color.brandInk)
          .lineLimit(1)
        Text("Grouped by recording day and 90-minute gaps before copying starts.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            Button("Select All") { vm.selectAllSessions() }
            Button("Clear Selection") { vm.clearSessionSelection() }
            Button("Select Today") { vm.selectTodaySessions() }
            Button("Select New Only") {
              selectNewOnly()
            }
            DatePicker(
              "Select by Date",
              selection: $vm.selectDate,
              displayedComponents: .date
            )
            .labelsHidden()
            Button("Select by Date") { vm.selectSessions(on: vm.selectDate) }
            Button(preflight.hasResults ? "Refresh Preflight" : "Run Preflight") {
              runPreflight()
            }
            .disabled(!canRunPreflight || preflight.isRunning)
            Button("Reload") {
              preflight.reset()
              // Keep prefersNewOnlySelection across rescan; Preflight refresh re-applies.
              vm.scan(settings: settings)
            }
          }
          .padding(.bottom, 2)
        }
        if vm.isScanning {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Scanning source in the background…")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }

      PreflightSummaryCard(
        preflight: preflight,
        canRun: canRunPreflight,
        onRun: runPreflight
      )

      if vm.sourceURL != nil, !vm.isScanning {
        LeftoverFilesCard(vm: vm)
      }

      ScrollView {
        LazyVStack(spacing: 12) {
          ForEach(vm.sessions) { session in
            SessionCard(
              session: session,
              selected: Binding(get: {
                vm.sessions.first(where: { $0.id == session.id })?.selected ?? false
              }, set: { vm.setSession(session, selected: $0) }),
              preflightResults: preflight.results,
              onToggleSession: { vm.toggleSession(session) },
              onSetClip: { clip, selected in
                vm.setClip(clip, in: session, selected: selected)
              },
              onQueueClipThumbnail: { clip in vm.queuePreviewThumbnail(for: clip) },
              onQueueSessionThumbnails: { session in
                vm.queuePreviewThumbnails(for: session, limit: 24)
              }
            )
          }
          if vm.sessions.isEmpty {
            ContentUnavailableView(
              "No sessions scanned",
              systemImage: "film.stack",
              description: Text("Add a source or reload the selected source.")
            )
            .padding(40)
          }
        }
      }
      progressSection
    }
    .padding(22)
    .frame(minWidth: 600, maxWidth: .infinity)
  }

  private var ingestPanel: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Ingest Setup")
          .font(.brand(20))
          .foregroundStyle(Color.brandInk)
        TextField("Project Name", text: $vm.projectName)
          .textFieldStyle(.roundedBorder)
        TextField("Shoot/Subfolder Name (optional)", text: $vm.shootName)
          .textFieldStyle(.roundedBorder)
        Divider()
        Text("Camera / Card Info")
          .font(.headline)
        TextField("Camera label (A-Cam, B-Cam)", text: $vm.cameraCardMetadata.cameraLabel)
          .textFieldStyle(.roundedBorder)
        if !vm.cameraLabelSuggestions.isEmpty {
          Picker("Recent label", selection: $vm.cameraCardMetadata.cameraLabel) {
            Text("Choose a suggestion").tag("")
            ForEach(vm.cameraLabelSuggestions, id: \.self) { Text($0).tag($0) }
          }
        }
        TextField("Camera name / model", text: $vm.cameraCardMetadata.cameraNameModel)
          .textFieldStyle(.roundedBorder)
        TextField("Operator", text: $vm.cameraCardMetadata.operatorName)
          .textFieldStyle(.roundedBorder)
        TextField("Card / reel name", text: $vm.cameraCardMetadata.cardOrReelName)
          .textFieldStyle(.roundedBorder)
        Toggle("Set shoot day", isOn: Binding(
          get: { vm.cameraCardMetadata.shootDay != nil },
          set: {
            vm.cameraCardMetadata.shootDay = $0
              ? (vm.cameraCardMetadata.shootDay ?? Date())
              : nil
          }
        ))
        if let shootDay = Binding($vm.cameraCardMetadata.shootDay) {
          DatePicker("Shoot day", selection: shootDay, displayedComponents: .date)
        }
        Text("Applied to copied clips from this source. Per-clip metadata remains editable after ingest.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Button("Change Destination", systemImage: "folder.badge.plus") {
          vm.chooseDestination()
        }
        Text(vm.destinationURL?.path ?? "No destination selected")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(3)
        Picker("Grouping", selection: $vm.groupingMode) {
          ForEach(IngestGroupingMode.allCases) { Text($0.rawValue).tag($0) }
        }
        Picker("Time Gap", selection: $vm.timeGap) {
          ForEach(IngestTimeGap.allCases) { Text($0.label).tag($0) }
        }
        .disabled(vm.groupingMode != .dateAndGap)
        Picker("Already Imported", selection: $vm.alreadyImportedMode) {
          ForEach(AlreadyImportedMode.allCases) { Text($0.rawValue).tag($0) }
        }
        Button(preflight.hasResults ? "Refresh Media Check" : "Check for Existing Media") {
          runPreflight()
        }
        .disabled(!canRunPreflight || preflight.isRunning)
        if preflight.hasResults {
          Text(
            "\(preflight.summary.newCount) new • "
            + "\(preflight.summary.alreadyImportedCount) imported • "
            + "\(preflight.summary.reviewCount) review"
          )
          .font(.caption.bold())
          .foregroundStyle(.secondary)
        }
        Toggle("Full checksum verification (recommended)", isOn: $settings.usesFullChecksums)
        Text(
          settings.usesFullChecksums
            ? "Each copy is read back from the drive and compared with what came off the card."
            : "Faster, but only file sizes are compared. A damaged copy of the right size will not be noticed."
        )
        .font(.caption)
        .foregroundStyle(settings.usesFullChecksums ? Color.secondary : Color.brandWarning)
        Picker("Thumbnail Quality", selection: $settings.thumbnailQualityRaw) {
          ForEach(ThumbnailQuality.allCases) {
            Text($0.rawValue.capitalized).tag($0.rawValue)
          }
        }
        Toggle("Rename files", isOn: $settings.renameFilesDuringIngest)
        Text("When enabled: [Project Name]-[YYYY][MM][DD]-[Sequence]. Original filenames remain in project metadata.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Toggle(
          "Generate thumbnails during ingest",
          isOn: $settings.generateThumbnailsDuringIngest
        )
        Text("\(AppBrand.appName) can use ingest downtime to prepare previews and local analysis after files are safely copied.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Picker("Backup Transfer Mode", selection: $settings.backupTransferMode) {
          Text("Primary only").tag("Primary only")
          Text("Primary + Backup 1").tag("Primary + Backup 1")
          Text("Primary + Backup 1 + Backup 2").tag("Primary + Backup 1 + Backup 2")
        }
        Button("Choose Backup 1") { vm.chooseBackup1(settings: settings) }
        Button("Choose Backup 2") { vm.chooseBackup2(settings: settings) }
        Divider()
        InfoRow("Sessions", "\(vm.selectedSessions.count) of \(vm.sessions.count)")
        InfoRow("Total Selected Videos", "\(vm.selectedClipCount)")
        InfoRow("Total Selected Size", FileSizeFormatterUtil.string(vm.selectedTotalSize))
        if !vm.otherFilesToCopy.isEmpty {
          InfoRow("Other Files", "\(vm.otherFilesToCopy.count)")
          InfoRow("Total Copy Size", FileSizeFormatterUtil.string(vm.totalCopySize))
        }
        if vm.destinationURL != nil {
          InfoRow(
            "Destination Free Space",
            vm.destinationFreeSpace.map { FileSizeFormatterUtil.string($0) } ?? "Could not confirm"
          )
        }
        ingestWarnings
        statusArea
        Spacer(minLength: 8)
        HStack(spacing: 10) {
          Button("Start Ingest", action: startIngest)
            .buttonStyle(.brand)
            .disabled(!canStart)
          Button("Cancel", action: cancelAndClose)
            .buttonStyle(.brandSecondary)
        }
      }
      .padding(20)
    }
    .frame(width: 360)
  }

  private var canStart: Bool {
    !vm.isIngesting
      && !vm.isScanning
      && !vm.isCheckingLeftovers
      && vm.backupBlockingIssue == nil
      && !preflight.isRunning
      && vm.hasAnythingToCopy
      && vm.nameValidationError == nil
      && vm.destinationConflictError == nil
      && vm.destinationURL != nil
      && vm.hasSufficientDestinationCapacity
  }

  private func startIngest() {
    Task {
      guard let project = await vm.start(settings: settings) else { return }
      // With the window closed there is nowhere to show the result.
      if isSimple, NewIngestWindowManager.shared.isOpen {
        finished = project
      } else {
        openProject(project)
        closeIngestWindow()
      }
    }
  }

  private func openFinished() {
    if let finished { openProject(finished) }
    closeIngestWindow()
  }

  /// A new window, so nothing chosen for the last card carries over.
  private func copyAnother() {
    closeIngestWindow()
    NewIngestWindowManager.shared.open(settings: settings, openProject: openProject)
  }

  private func cancelAndClose() {
    vm.cancelPreviewThumbnailWork()
    if vm.isIngesting { vm.ingestService.cancel() }
    closeIngestWindow()
  }

  /// Problems with space, folders and skipped clips, shown in both views.
  @ViewBuilder private var ingestWarnings: some View {
    if let capacityMessage = vm.destinationCapacityMessage {
      Label(
        capacityMessage,
        systemImage: vm.destinationCapacityStatus == .insufficient
          ? "exclamationmark.octagon.fill"
          : "exclamationmark.triangle.fill"
      )
      .font(.caption)
      .foregroundStyle(
        vm.destinationCapacityStatus == .insufficient ? Color.red : Color.brandWarning
      )
    }
    if let conflict = vm.destinationConflictError {
      Label(conflict, systemImage: "exclamationmark.octagon.fill")
        .font(.caption)
        .foregroundStyle(Color.red)
    }
    if let issue = vm.backupBlockingIssue {
      Label(issue, systemImage: "exclamationmark.octagon.fill")
        .font(.caption)
        .foregroundStyle(Color.red)
    }
    ForEach(vm.backupWarnings, id: \.self) { warning in
      Label(warning, systemImage: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(Color.brandWarning)
    }
    if skippedReviewCount > 0 {
      Label(
        "\(skippedReviewCount) possible duplicate\(skippedReviewCount == 1 ? " is" : "s are") not selected and will not be copied. Check them before formatting the card.",
        systemImage: "exclamationmark.triangle.fill"
      )
      .font(.caption)
      .foregroundStyle(Color.brandWarning)
    }
  }

  @ViewBuilder private var simpleWarnings: some View {
    ingestWarnings
    if let message = vm.nameValidationError ?? vm.error {
      Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
    }
  }

  /// Everything the backup check depends on, as one comparable value.
  private var backupCheckInputs: [String] {
    [
      settings.backupTransferMode, settings.backupDestination1Path, settings.backupDestination2Path,
      vm.sourceURL?.path ?? "", vm.destinationURL?.path ?? "", vm.detectedCardType.rawValue,
      String(vm.totalCopySize),
    ]
  }

  private var skippedReviewCount: Int {
    vm.sessions.flatMap(\.clips)
      .filter { !$0.selected && preflight.results[$0.id]?.status.needsReview == true }
      .count
  }

  private var canRunPreflight: Bool {
    !vm.isIngesting && !vm.isScanning && !vm.videos.isEmpty && vm.destinationURL != nil
  }

  private func runPreflight() {
    Task {
      await preflight.run(ingest: vm, settings: settings)
    }
  }

  /// Select New Only is gated on PreflightMediaCheck statuses.
  /// If results are missing, run Preflight first, then select `.newMedia` only.
  private func selectNewOnly() {
    vm.prefersNewOnlySelection = true
    if preflight.hasResults {
      preflight.applyNewOnlySelection(to: vm)
      return
    }
    guard canRunPreflight else {
      vm.selectNewOnlySessions()
      return
    }
    Task {
      await preflight.run(ingest: vm, settings: settings)
      // run() re-applies when prefersNewOnlySelection / skipAlreadyCopied is set
    }
  }

  private func closeIngestWindow() {
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }

  @ViewBuilder private var statusArea: some View {
    let message = vm.statusMessage
    if !message.isEmpty {
      Label(
        message,
        systemImage: vm.error == nil
          ? "info.circle"
          : "exclamationmark.triangle.fill"
      )
      .font(.caption)
      .foregroundStyle(vm.error == nil ? Color.secondary : Color.red)
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        (vm.error == nil ? Color.secondary : Color.red).opacity(0.10),
        in: RoundedRectangle(cornerRadius: 10)
      )
    }
  }

  @ViewBuilder private var progressSection: some View {
    if vm.isIngesting {
      CardContainer {
        VStack(alignment: .leading, spacing: 10) {
          Label("Copy Progress", systemImage: "arrow.down.doc")
            .font(.headline)
          IngestProgressView(progress: vm.progress)
          HStack {
            Button("Pause") { vm.ingestService.pause() }
            Button("Resume") { vm.ingestService.resume() }
            Button("Cancel") { vm.ingestService.cancel() }
          }
        }
      }
    }
    if let summary = vm.canceledSummary {
      Text(summary).foregroundStyle(Color.brandWarning)
    }
  }
}
