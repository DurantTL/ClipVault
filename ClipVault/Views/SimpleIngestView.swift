import SwiftUI

/// What to tell someone when a copy ends. Never says more than was checked.
struct CopyOutcome: Equatable {
  var title: String
  var detail: String
  var isComplete: Bool

  init(project: ClipVaultProject, backupRoles: Set<DestinationRole>) {
    let files = project.clips.count + project.extraFiles.count
    let missingBackups =
      project.clipsMissingBackups(configured: backupRoles) + project.extraFilesMissingBackups(configured: backupRoles)
    guard project.ingestStatus == .complete else {
      let copied = project.copiedClipCount
      isComplete = false
      title = project.ingestStatus == .canceled ? "Stopped before the end" : "Not everything was copied"
      detail =
        "\(copied) of \(project.totalSelectedClips) clips were copied. Keep the card as it is, then open the project to continue."
      return
    }
    guard missingBackups == 0 else {
      isComplete = false
      title = "Copied, but the backup is not finished"
      detail =
        "\(missingBackups) of \(files) files do not have a verified backup yet. Open the project to try the backup again."
      return
    }
    let fullyChecked =
      project.clips.allSatisfy { $0.primaryVerificationMethodLabel == VerificationMethod.sha256.label }
      && project.extraFiles.allSatisfy { $0.record(for: .primary)?.verificationMethod == .sha256 }
    let size = project.clips.reduce(0) { $0 + $1.fileSize } + project.extraFiles.reduce(0) { $0 + $1.size }
    isComplete = true
    title = fullyChecked ? "Copied and verified" : "Copied, sizes checked"
    detail =
      "\(files) file\(files == 1 ? "" : "s"), \(FileSizeFormatterUtil.string(size))"
      + (backupRoles.isEmpty ? "" : ", with a backup")
      + (fullyChecked
        ? ". Every copy was read back and compared with the card." : ". Only file sizes were compared.")
  }
}

/// One question, one button. Uses the same view model, checks and copy as the
/// full ingest window.
struct SimpleIngestView<Warnings: View>: View {
  @EnvironmentObject var settings: AppSettings
  @ObservedObject var vm: NewIngestViewModel
  let canStart: Bool
  let finished: ClipVaultProject?
  let start: () -> Void
  let close: () -> Void
  let openFinished: () -> Void
  let copyAnother: () -> Void
  @ViewBuilder let warnings: () -> Warnings

  private var outcome: CopyOutcome? {
    finished.map { CopyOutcome(project: $0, backupRoles: IngestService.configuredBackupRoles(for: settings)) }
  }

  private var phase: CameraCardArt.Phase {
    if let outcome { return outcome.isComplete ? .done : .attention }
    return vm.isIngesting ? .copying : .ready
  }

  var body: some View {
    HStack(spacing: 0) {
      card
      GeometryReader { space in
        ScrollView {
          VStack(alignment: .leading, spacing: 22) {
            if let finished, let outcome {
              done(finished, outcome)
            } else if vm.isIngesting {
              copying
            } else {
              choosing
            }
          }
          .foregroundStyle(Color.brandInk)
          .padding(.horizontal, 56)
          .padding(.vertical, 36)
          .frame(maxWidth: 860, alignment: .leading)
          .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: .center)
        }
      }
    }
    .background(Color.brandPage)
  }

  private var card: some View {
    VStack(spacing: 22) {
      CameraCardArt(phase: phase).frame(maxWidth: 220)
      Text(finished == nil ? vm.sourceURL?.lastPathComponent ?? "Insert a camera card" : vm.sourceURL?.lastPathComponent ?? "")
        .font(.title3.bold())
        .foregroundStyle(Color.brandInk)
        .multilineTextAlignment(.center)
        .lineLimit(2)
    }
    .padding(28)
    .frame(width: 350)
    .frame(maxHeight: .infinity)
    .background(phase.backdrop)
  }

  private func heading(_ text: String) -> some View {
    Text(text).font(.brand(44)).fixedSize(horizontal: false, vertical: true)
  }

  private func warning(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle.fill")
      .font(.title3.weight(.semibold))
      .foregroundStyle(Color.brandWarning)
      .fixedSize(horizontal: false, vertical: true)
  }

  // MARK: - Choosing

  @ViewBuilder private var choosing: some View {
    heading(vm.sourceURL == nil ? "Which card?" : "What should we copy?")
    if vm.sourceURL == nil {
      sourceList
    } else {
      sourceMenu
    }
    if vm.isScanning {
      HStack {
        ProgressView().controlSize(.small)
        Text("Looking at the card…").font(.title3)
      }
    } else if vm.sourceURL != nil {
      if vm.sessions.isEmpty {
        Text("No clips found on this source.").font(.title3).foregroundStyle(Color.brandMuted)
      }
      VStack(spacing: 10) {
        ForEach(vm.sessions) { session in
          choice(
            session.title,
            detail: "\(session.selectedClipCount) of \(session.clips.count) clips",
            size: session.totalSize,
            isOn: Binding(
              get: { vm.sessions.first { $0.id == session.id }?.selected ?? false },
              set: { vm.setSession(session, selected: $0) }))
        }
        if let files = vm.leftovers?.filesToCopy, !files.isEmpty {
          choice(
            "Photos, audio and other files", detail: "\(files.count) file\(files.count == 1 ? "" : "s")",
            size: files.reduce(0) { $0 + $1.size }, isOn: $settings.copyOtherFiles)
        }
      }
      if let message = vm.leftoverSummary.message, !vm.isCheckingLeftovers { warning(message) }
      destination
      warnings()
      HStack(spacing: 12) {
        Button("Copy \(FileSizeFormatterUtil.string(vm.totalCopySize))", action: start)
          .buttonStyle(.brandLarge)
          .disabled(!canStart)
        Button("Cancel", action: close).buttonStyle(.brandSecondaryLarge)
      }
    }
  }

  private var sourceList: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(vm.sourceOptions + vm.recentManualSources) { option in
        Button { vm.selectDetectedSource(option, settings: settings) } label: {
          HStack(spacing: 16) {
            Image(systemName: option.iconName).font(.title2).foregroundStyle(Color.brandText).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
              Text(option.name).font(.system(size: 18, weight: .bold)).lineLimit(1)
              Text(option.isAvailable ? option.capacitySummary : "Disconnected").foregroundStyle(Color.brandMuted)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Color.brandMuted)
          }
          .padding(.horizontal, 20)
          .padding(.vertical, 14)
          .background(Color.brandPale, in: RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!option.isAvailable)
      }
      if vm.sourceOptions.isEmpty {
        Text("No card or drive is connected yet.").font(.title3).foregroundStyle(Color.brandMuted)
      }
      HStack(spacing: 12) {
        Button("Other Folder…") { vm.chooseSource(settings: settings) }
        Button("Look Again") { vm.refreshSources() }
      }
      .buttonStyle(.brandSecondary)
    }
  }

  private var sourceMenu: some View {
    HStack {
      Text("From").foregroundStyle(Color.brandMuted)
      BrandMenu(title: vm.sourceURL?.lastPathComponent ?? "Choose a card or drive", size: .regular) {
        ForEach(vm.sourceOptions + vm.recentManualSources) { option in
          Button(option.name) { vm.selectDetectedSource(option, settings: settings) }
        }
        Divider()
        Button("Other Folder…") { vm.chooseSource(settings: settings) }
        Button("Look Again") { vm.refreshSources() }
      }
    }
    .font(.title3)
  }

  private var destination: some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 10) {
      GridRow {
        Text("Name").foregroundStyle(Color.brandMuted)
        TextField("Project name", text: $vm.projectName)
          .textFieldStyle(.plain)
          .padding(.horizontal, 12)
          .frame(height: 40)
          .overlay(RoundedRectangle(cornerRadius: BrandRadius.control, style: .continuous).strokeBorder(Color.brandEdge, lineWidth: 1.5))
      }
      GridRow {
        Text("Copy to").foregroundStyle(Color.brandMuted)
        HStack(spacing: 12) {
          Text(vm.destinationURL?.path ?? "Not chosen yet").bold().lineLimit(1).truncationMode(.middle)
          Button(vm.destinationURL == nil ? "Choose…" : "Change…") { vm.chooseDestination() }
            .buttonStyle(.brandSecondary)
        }
      }
      GridRow {
        Text("Backup").foregroundStyle(Color.brandMuted)
        Text(backupText).lineLimit(1).truncationMode(.middle)
      }
      GridRow {
        Text("Check").foregroundStyle(Color.brandMuted)
        Text(
          settings.usesFullChecksums
            ? "Every copy is read back and compared with the card."
            : "Only file sizes are compared. Turn on full checksum verification in Settings for a complete check.")
      }
    }
    .font(.title3)
  }

  private var backupText: String {
    let roles = IngestService.configuredBackupRoles(for: settings)
    var folders: [String] = []
    if roles.contains(.backup1) { folders.append(settings.backupDestination1Path) }
    if roles.contains(.backup2) { folders.append(settings.backupDestination2Path) }
    folders.removeAll(where: \.isEmpty)
    return folders.isEmpty ? "None. Switch to Full to add one." : folders.joined(separator: " and ")
  }

  private func choice(_ title: String, detail: String, size: Int64, isOn: Binding<Bool>) -> some View {
    Button { isOn.wrappedValue.toggle() } label: {
      HStack(spacing: 16) {
        Image(systemName: isOn.wrappedValue ? "checkmark.square.fill" : "square")
          .font(.system(size: 26, weight: .medium))
          .foregroundStyle(isOn.wrappedValue ? Color.brandText : .brandMuted)
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.system(size: 19, weight: .bold))
          Text(detail).font(.title3).foregroundStyle(Color.brandMuted)
        }
        Spacer()
        Text(FileSizeFormatterUtil.string(size)).font(.title3).monospacedDigit()
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      .background(Color.brandPale, in: RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityRepresentation { Toggle("\(title), \(detail)", isOn: isOn) }
  }

  // MARK: - Copying and done

  @ViewBuilder private var copying: some View {
    heading("Leave the card in")
    Text("\(vm.progress.message): \(vm.progress.currentFilename)")
      .font(.title3)
      .foregroundStyle(Color.brandMuted)
      .lineLimit(1)
      .truncationMode(.middle)
    HStack(spacing: 18) {
      BrandProgressBar(value: vm.progress.fraction, height: 24)
      Text("\(Int(vm.progress.fraction * 100))%").font(.system(size: 26, weight: .bold)).monospacedDigit()
    }
    Text("File \(vm.progress.currentIndex) of \(vm.progress.totalCount). Stopping is safe, and you can continue later.")
      .font(.title3)
      .foregroundStyle(Color.brandMuted)
    CopyControls(service: vm.ingestService, spacing: 12)
      .buttonStyle(.brandSecondaryLarge)
  }

  @ViewBuilder private func done(_ project: ClipVaultProject, _ outcome: CopyOutcome) -> some View {
    heading(outcome.title)
    Text(outcome.detail)
      .font(.title2)
      .foregroundStyle(Color.brandMuted)
      .fixedSize(horizontal: false, vertical: true)
    if let message = project.leftovers?.message { warning(message) }
    HStack(spacing: 12) {
      Button(outcome.isComplete ? "Choose the Best Clips" : "Open the Project", action: openFinished)
        .buttonStyle(.brandLarge)
      Button("Copy Another Card", action: copyAnother).buttonStyle(.brandSecondaryLarge)
    }
  }
}

/// Pause turns into Resume while paused, so only the one that does something shows.
struct CopyControls: View {
  let service: IngestService
  var spacing: CGFloat = 8
  @State private var isPaused = false

  var body: some View {
    HStack(spacing: spacing) {
      Button(isPaused ? "Resume" : "Pause") {
        if isPaused { service.resume() } else { service.pause() }
        isPaused = service.isPausedNow
      }
      Button("Stop") { service.cancel() }
    }
    .onAppear { isPaused = service.isPausedNow }
  }
}
