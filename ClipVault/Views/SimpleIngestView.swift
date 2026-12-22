import SwiftUI

/// One question, one button. Uses the same view model, checks and copy as the
/// full ingest window.
struct SimpleIngestView<Warnings: View>: View {
  @EnvironmentObject var settings: AppSettings
  @ObservedObject var vm: NewIngestViewModel
  let canStart: Bool
  let start: () -> Void
  let close: () -> Void
  @ViewBuilder let warnings: () -> Warnings

  var body: some View {
    HStack(spacing: 0) {
      card
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          if vm.isIngesting { copying } else { choosing }
        }
        .padding(40)
        .frame(maxWidth: 820, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
  }

  private var card: some View {
    ZStack {
      (vm.isIngesting ? Color.orange.opacity(0.35) : Color.brandTeal.opacity(0.18))
      VStack(spacing: 18) {
        Image(systemName: vm.isIngesting ? "sdcard.fill" : "sdcard")
          .font(.system(size: 150, weight: .light))
          .foregroundStyle(vm.isIngesting ? Color.orange : Color.brandTeal)
          .accessibilityHidden(true)
        Text(vm.isIngesting ? "Leave the card in" : vm.sourceURL?.lastPathComponent ?? "Insert a camera card")
          .font(.title3.bold())
          .multilineTextAlignment(.center)
      }
      .padding(24)
    }
    .frame(width: 330)
  }

  @ViewBuilder private var choosing: some View {
    Text(vm.sourceURL == nil ? "Which card?" : "What should we copy?")
      .font(.system(size: 38, weight: .heavy))
    HStack {
      Menu(vm.sourceURL?.lastPathComponent ?? "Choose a card or drive") {
        ForEach(vm.sourceOptions + vm.recentManualSources) { option in
          Button(option.name) { vm.selectDetectedSource(option, settings: settings) }
        }
        Divider()
        Button("Other Folder…") { vm.chooseSource(settings: settings) }
      }
      .fixedSize()
      .controlSize(.large)
      Button("Refresh", systemImage: "arrow.clockwise") { vm.refreshSources() }
        .labelStyle(.iconOnly)
    }
    if vm.isScanning {
      HStack {
        ProgressView().controlSize(.small)
        Text("Looking at the card…")
      }
    } else if vm.sourceURL != nil {
      if vm.sessions.isEmpty { Text("No clips found on this source.").foregroundStyle(.secondary) }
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
          "Photos, audio and other files", detail: "\(files.count) files",
          size: files.reduce(0) { $0 + $1.size }, isOn: $settings.copyOtherFiles)
      }
      if let message = vm.leftoverSummary.message, !vm.isCheckingLeftovers {
        Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      }
      destination
      warnings()
      HStack(spacing: 12) {
        Button(action: start) {
          Text("Copy \(FileSizeFormatterUtil.string(vm.totalCopySize))")
            .font(.title3.bold())
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .tint(.brandTeal)
        .controlSize(.large)
        .disabled(!canStart)
        Button("Cancel", action: close).controlSize(.large)
      }
    }
  }

  private var destination: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Name").frame(width: 70, alignment: .leading)
        TextField("Project name", text: $vm.projectName).textFieldStyle(.roundedBorder)
      }
      HStack {
        Text("Copy to").frame(width: 70, alignment: .leading)
        Text(vm.destinationURL?.path ?? "Not chosen yet").bold().lineLimit(1).truncationMode(.middle)
        Button(vm.destinationURL == nil ? "Choose…" : "Change…") { vm.chooseDestination() }
      }
      HStack {
        Text("Backup").frame(width: 70, alignment: .leading)
        Text(backupText).lineLimit(1).truncationMode(.middle)
      }
      Text(
        settings.usesFullChecksums
          ? "Every copy is read back and compared with the card."
          : "Only file sizes are compared. Turn on full checksum verification in Settings for a complete check."
      )
      .foregroundStyle(.secondary)
    }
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
    Toggle(isOn: isOn) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.title3.bold())
          Text(detail).foregroundStyle(.secondary)
        }
        Spacer()
        Text(FileSizeFormatterUtil.string(size)).monospacedDigit()
      }
      .padding(.leading, 8)
      .contentShape(Rectangle())
    }
    .toggleStyle(.checkbox)
    .padding(16)
    .background(Color.brandTeal.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
  }

  @ViewBuilder private var copying: some View {
    Text("Leave the card in").font(.system(size: 38, weight: .heavy))
    Text("\(vm.progress.message): \(vm.progress.currentFilename)")
      .font(.title3)
      .lineLimit(1)
      .truncationMode(.middle)
    ProgressView(value: vm.progress.fraction) {
      Text("File \(vm.progress.currentIndex) of \(vm.progress.totalCount)")
    } currentValueLabel: {
      Text("\(Int(vm.progress.fraction * 100))%").monospacedDigit()
    }
    .tint(.orange)
    .controlSize(.large)
    HStack {
      Button("Pause") { vm.ingestService.pause() }
      Button("Resume") { vm.ingestService.resume() }
      Button("Stop") { vm.ingestService.cancel() }
    }
    .controlSize(.large)
    Text("Stopping is safe. You can resume later from the library.").foregroundStyle(.secondary)
  }
}
