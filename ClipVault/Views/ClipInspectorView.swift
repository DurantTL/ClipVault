import AppKit
import SwiftUI

struct ClipInspectorView: View {
  let clip: Clip?
  @ObservedObject var vm: LibraryViewModel
  @AppStorage("inspectorShowsMeasurements") private var showsMeasurements = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let clip {
          CardContainer {
            VStack(alignment: .leading, spacing: 12) {
              Label("Clip Summary", systemImage: "film")
                .font(.headline)
              Text(clip.currentFilename)
                .font(.title3.bold())
                .lineLimit(2)
              HStack {
                Button("Preview / Play", systemImage: "play.fill") { vm.previewSelected() }
                  .buttonStyle(.brandCompactPrimary)
                  .disabled(clip.currentPath.isEmpty)
                Button("Reveal", systemImage: "arrow.up.forward.app") { vm.reveal() }
                  .disabled(clip.currentPath.isEmpty)
              }
              Picker("Cull Status", selection: Binding(get: { clip.cullStatus }, set: { vm.setStatus($0) })) {
                ForEach(CullStatus.allCases) { Text($0.label).tag($0) }
              }
              HStack {
                Text("Rating")
                  .font(.caption)
                Spacer()
                StarRatingView(rating: clip.rating) { vm.setRating($0) }
                if clip.rating > 0 {
                  Button("Clear") { vm.setRating(0) }
                }
              }
            }
          }
          metadataSections(clip)
        } else {
          ContentUnavailableView(
            "No clip selected",
            systemImage: "rectangle.dashed",
            description: Text("Select a clip to preview metadata, paths, and culling controls.")
          )
          .padding(24)
        }
      }
      .padding()
    }
    .frame(minWidth: 320)
    .buttonStyle(.brandCompact)
    .background(Color.brandPage)
  }

  @ViewBuilder private func metadataSections(_ clip: Clip) -> some View {
    inspectorCard("Picture and Sound", systemImage: "checklist") { analysis(clip) }

    inspectorCard("Production Metadata", systemImage: "tag") {
      editable("Title", \.title)
      editable("Description", \.description)
      editable("Tags", \.productionTags, placeholder: "tag, tag")
      editable("People", \.people, placeholder: "person, person")
      editable("Location", \.location)
      editable("Scene", \.scene)
      Picker("Shot Type", selection: bind(\.shotType)) {
        ForEach(["", "Wide", "Medium", "Close-Up", "Detail", "Crowd", "Speaker", "Interview", "B-Roll", "Screen/Slides", "Other"], id: \.self) { value in
          Text(value.isEmpty ? "None" : value).tag(value)
        }
      }
      DatePicker(
        "Manual Shot Time",
        selection: Binding(
          get: { clip.manualShotTime ?? clip.effectiveShotTime ?? Date() },
          set: { value in vm.updateSelected { $0.manualShotTime = value; $0.shotTimeSource = .manual } }
        )
      )
      HStack {
        Button("Use Current Time") { vm.updateSelected { $0.manualShotTime = Date(); $0.shotTimeSource = .manual } }
        Button("Clear Manual Shot Time") { vm.updateSelected { $0.manualShotTime = nil } }
          .disabled(clip.manualShotTime == nil)
      }
      editable("Notes", \.customNotes)
      Toggle("Favorite", isOn: bind(\.favorite))
      Toggle("B-Roll", isOn: bind(\.isBroll))
      Toggle("Sermon", isOn: bind(\.isSermon))
      Toggle("Interview", isOn: bind(\.isInterview))
      Toggle("Social Clip Candidate", isOn: bind(\.isSocialClipCandidate))
    }

    inspectorCard("Technical Metadata", systemImage: "waveform.path.ecg.rectangle") {
      InfoRow("Duration", DurationFormatterUtil.string(clip.duration))
      InfoRow("Size", FileSizeFormatterUtil.string(clip.fileSize))
      InfoRow("Resolution", "\(clip.width.map(String.init) ?? "?") × \(clip.height.map(String.init) ?? "?")")
      InfoRow("Frame Rate", clip.frameRate.map { String(format: "%.2f", $0) } ?? "?")
      InfoRow("Codec", clip.codec ?? "Unavailable")
      if clip.destinationRecords.isEmpty {
        InfoRow("Verification", clip.verificationStatus.rawValue.capitalized)
      } else {
        ForEach(clip.destinationRecords) { record in
          InfoRow(record.role.label, record.statusText)
        }
      }
      InfoRow("Audio", clip.hasAudio == true ? "Has Audio" : "No Audio / Unknown")
      InfoRow("Shot Time", clip.effectiveShotTime.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .medium) } ?? "Unavailable")
      InfoRow("Shot Time Source", clip.manualShotTime == nil ? clip.shotTimeSource.label : ShotTimeSource.manual.label)
    }

    inspectorCard("Automatic Tags", systemImage: "sparkles", startsOpen: false) {
      TagCloud(tags: clip.automaticTags)
    }

    inspectorCard("Paths", systemImage: "folder", startsOpen: false) {
      Text("Source: \(clip.originalSourcePath)")
        .font(.caption)
        .textSelection(.enabled)
      Text("Destination: \(clip.currentPath)")
        .font(.caption)
        .textSelection(.enabled)
      Button("Copy Destination Path") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(clip.currentPath, forType: .string)
      }
      Button("Reveal in Finder") { vm.reveal() }
    }

    if let message = clip.errorMessage {
      CardContainer {
        Label(message, systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(Color.brandDanger)
      }
    }
  }

  /// What to know first, then each check with problems on top, then the numbers.
  @ViewBuilder private func analysis(_ clip: Clip) -> some View {
    if let progress = vm.analysisProgress {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(progress.clipID == clip.id ? "Checking this clip…" : "Checking clip \(progress.number) of \(progress.total)…")
          .font(.callout.bold())
        Spacer(minLength: 0)
        Button("Stop") { vm.cancelAnalysis() }
      }
    } else if clip.needsNewAnalysis {
      Label("These are old results. Check this clip again.", systemImage: "arrow.clockwise.circle.fill")
        .font(.callout.bold())
        .foregroundStyle(Color.brandWarning)
    }
    if let suggestion = vm.project.suggestions()[clip.id] {
      HStack(spacing: 8) {
        StatusBadge(status: CullStatus.status(forRating: suggestion.stars))
        Text("Suggested: \(suggestion.stars) of 5").font(.callout.bold())
        Spacer(minLength: 0)
        if suggestion.stars != clip.rating {
          Button("Use") { vm.applyRatings([clip.id: suggestion.stars]) }
            .help("Rate this clip \(suggestion.stars) of 5")
        }
      }
      if let best = suggestion.bestPart, let text = suggestion.bestPartText {
        Button(text, systemImage: "play.fill") { vm.play(clip, from: best.lowerBound) }
      }
      Divider()
      ForEach(suggestion.findings) { FindingRow(finding: $0) }
    } else {
      Text(noResults(clip)).font(.callout).foregroundStyle(.secondary)
    }
    HStack {
      Button(clip.analysisStatus == .complete ? "Check Again" : "Check This Clip") { vm.analyzeSelectedClip() }
        .buttonStyle(
          BrandButtonStyle(kind: clip.needsNewAnalysis || clip.sections.isEmpty ? .primary : .secondary, size: .compact))
      BrandMenu(title: "More Clips") {
        Button("Check Visible Clips") { vm.analyzeVisibleClips() }
        Button("Check All Clips") { vm.analyzeAllClips() }
      }
    }
    .disabled(vm.isAnalyzing)
    if clip.analysisStatus == .complete {
      DisclosureGroup("Measurements", isExpanded: $showsMeasurements) { measurements(clip) }
        .font(.callout)
    }
    if !clip.sections.isEmpty, !clip.needsNewAnalysis {
      Text("Looked at \(clip.sections.count) place\(clip.sections.count == 1 ? "" : "s") in this clip.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    Text("Checked on this Mac. A shot made soft, dark or shaky on purpose can be marked as a problem.")
      .font(.caption)
      .foregroundStyle(.secondary)
  }

  private func noResults(_ clip: Clip) -> String {
    switch clip.analysisStatus {
    case .analyzing: return "Checking this clip…"
    case .failed: return "This clip could not be checked."
    case .complete: return "Checked by an earlier version. Check it again to see results."
    case .notAnalyzed, .canceled: return "Not checked yet."
    }
  }

  @ViewBuilder private func measurements(_ clip: Clip) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      InfoRow("Quality", number(vm.project.suggestions()[clip.id]?.quality ?? clip.analysisQualityScore))
      InfoRow("Focus", number(clip.sharpnessScore ?? clip.focusScore))
      InfoRow("Steadiness", number(clip.steadinessScore))
      InfoRow("Brightness", number(clip.brightnessScore))
      InfoRow("Contrast", number(clip.contrastScore))
      InfoRow("White Balance", whiteBalanceLabel(clip))
      InfoRow("Most Faces at Once", clip.maxFaceCount.map(String.init) ?? "Not measured")
      InfoRow("Different Faces", clip.uniqueFaceAppearanceCount.map { "About \($0)" } ?? "Not measured")
      InfoRow("Face Visibility", clip.hasFaces ? number(clip.faceVisibilityScore) : "No faces")
      if let channels = clip.audioHealth?.channels {
        ForEach(channels.indices, id: \.self) { index in
          let channel = channels[index]
          InfoRow(
            "Channel \(index + 1)",
            String(
              format: "average %.0f dB, peak %.0f dB, %.0f%% silent", channel.average, channel.peak,
              channel.silentShare * 100))
        }
      }
      InfoRow("Frames Checked", clip.sampledFrameCount.map(String.init) ?? "Not measured")
    }
    .padding(.top, 8)
  }

  private func number(_ value: Double?) -> String {
    value.map { String(format: "%.0f of 100", $0) } ?? "Not measured"
  }

  private func whiteBalanceLabel(_ clip: Clip) -> String {
    guard let kelvin = clip.whiteBalanceKelvin else { return "Unavailable" }
    let confidence = clip.whiteBalanceConfidence ?? 0
    let level = confidence >= 70 ? "High" : confidence >= 45 ? "Medium" : "Low"
    let prefix = clip.whiteBalanceSource == "cameraMetadata" ? "" : "Approx. "
    return "\(prefix)\(kelvin)K, \(level) Confidence"
  }

  private func inspectorCard<Content: View>(
    _ title: String, systemImage: String, startsOpen: Bool = true, @ViewBuilder content: () -> Content
  ) -> some View {
    InspectorCard(title: title, systemImage: systemImage, startsOpen: startsOpen, content: content())
  }

  private func bind<Value>(_ keyPath: WritableKeyPath<Clip, Value>) -> Binding<Value> {
    Binding(
      get: { clip?[keyPath: keyPath] ?? vm.selectedClip![keyPath: keyPath] },
      set: { value in vm.updateSelected { $0[keyPath: keyPath] = value } }
    )
  }

  private func editable(_ title: String, _ keyPath: WritableKeyPath<Clip, String>) -> some View {
    TextField(title, text: bind(keyPath))
      .textFieldStyle(.roundedBorder)
  }

  private func editable(_ title: String, _ keyPath: WritableKeyPath<Clip, [String]>, placeholder: String) -> some View {
    TextField(
      placeholder,
      text: Binding(
        get: { (clip?[keyPath: keyPath] ?? []).joined(separator: ", ") },
        set: { value in
          vm.updateSelected {
            $0[keyPath: keyPath] = value
              .split(separator: ",")
              .map { $0.trimmingCharacters(in: .whitespaces) }
              .filter { !$0.isEmpty }
          }
        }
      )
    )
    .textFieldStyle(.roundedBorder)
  }
}

/// A card that folds away and stays that way for every clip.
private struct InspectorCard<Content: View>: View {
  let title: String
  let systemImage: String
  let content: Content
  @AppStorage private var isOpen: Bool

  init(title: String, systemImage: String, startsOpen: Bool, content: Content) {
    self.title = title
    self.systemImage = systemImage
    self.content = content
    _isOpen = AppStorage(wrappedValue: startsOpen, "inspectorOpen.\(title)")
  }

  var body: some View {
    CardContainer {
      VStack(alignment: .leading, spacing: 10) {
        Button { isOpen.toggle() } label: {
          HStack {
            Label(title, systemImage: systemImage).font(.headline)
            Spacer()
            Image(systemName: isOpen ? "chevron.down" : "chevron.right").foregroundStyle(Color.brandMuted)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Open" : "Closed")
        if isOpen { content }
      }
    }
  }
}

private struct FindingRow: View {
  let finding: ClipFinding

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: finding.level == .problem ? "exclamationmark.triangle.fill" : finding.icon)
          .frame(width: 18)
        Text(finding.title)
        Spacer(minLength: 8)
        Text(finding.text)
          .fontWeight(finding.level == .problem ? .bold : .regular)
          .multilineTextAlignment(.trailing)
        if let score = finding.score {
          BrandProgressBar(value: score / 100, height: 6).frame(width: 44)
        }
      }
      if let detail = finding.detail {
        Text(detail)
          .font(.caption)
          .foregroundStyle(Color.brandWarning)
          .padding(.leading, 26)
      }
      if let detail = finding.goodDetail {
        Text(detail)
          .font(.caption)
          .foregroundStyle(Color.brandText)
          .padding(.leading, 26)
      }
    }
    .font(.callout)
    .foregroundStyle(color)
    .accessibilityElement(children: .combine)
  }

  private var color: Color {
    switch finding.level {
    case .problem: return .brandWarning
    case .good: return .brandText
    case .fair: return .brandInk
    case .notJudged: return .brandMuted
    }
  }
}

struct InfoRow: View {
  let title: String
  let value: String

  init(_ title: String, _ value: String) {
    self.title = title
    self.value = value
  }

  var body: some View {
    HStack {
      Text(title)
      Spacer()
      Text(value).foregroundStyle(.secondary)
    }
    .font(.caption)
  }
}

struct TagCloud: View {
  let tags: [String]

  var body: some View {
    if tags.isEmpty {
      Text("No automatic tags yet. Run Analyze Locally to add rule-based tags.")
        .foregroundStyle(.secondary)
    } else {
      FlowLayout(tags: tags)
    }
  }
}

struct FlowLayout: View {
  let tags: [String]

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 6)], alignment: .leading, spacing: 6) {
      ForEach(tags, id: \.self) { tag in
        Text(tag)
          .font(.caption)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(.quaternary, in: Capsule())
      }
    }
  }
}
