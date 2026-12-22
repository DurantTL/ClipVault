import AppKit
import SwiftUI

struct ClipInspectorView: View {
  let clip: Clip?
  @ObservedObject var vm: LibraryViewModel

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
                  .buttonStyle(.borderedProminent)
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
                    .controlSize(.mini)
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
    .background(Color(nsColor: .windowBackgroundColor))
  }

  @ViewBuilder private func metadataSections(_ clip: Clip) -> some View {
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

    inspectorCard("Analysis", systemImage: "waveform.and.magnifyingglass") {
      let suggestion = vm.project.suggestions()[clip.id]
      InfoRow("Analysis Status", clip.needsNewAnalysis ? "Older check, analyze again" : clip.analysisStatus.label)
      InfoRow("Quality Score", analysisValue(suggestion?.quality ?? clip.analysisQualityScore))
      InfoRow("Suggested Rating", (suggestion?.stars ?? clip.suggestedRating).map { "\($0) of 5" } ?? "Not analyzed")
      if let suggestion {
        Text(suggestion.reason).font(.caption)
        if let best = suggestion.bestPart, let text = suggestion.bestPartText {
          Button(text, systemImage: "play.fill") { vm.play(clip, from: best.lowerBound) }
            .controlSize(.small)
        }
      }
      if let suggested = suggestion?.stars ?? clip.suggestedRating, suggested != clip.rating {
        Button("Apply Suggested Rating (\(suggested)★)") { vm.setRating(suggested) }
          .controlSize(.small)
      }
      InfoRow("Focus", analysisValue(clip.focusScore, suffix: clip.focusWarning ? " — Possibly Out of Focus" : " — Sharp/Usable"))
      InfoRow("Stability", analysisValue(clip.stabilityScore, suffix: clip.possiblyShaky ? " — Possibly Shaky" : " — Stable"))
      InfoRow("Brightness", analysisValue(clip.brightnessScore, suffix: exposureLabel(clip)))
      InfoRow("Contrast", analysisValue(clip.contrastScore, suffix: (clip.contrastScore ?? 100) < 18 ? " — Low Contrast" : ""))
      InfoRow("White Balance", whiteBalanceLabel(clip))
      InfoRow("Faces", clip.maxFaceCount.map { "\($0) detected" } ?? "Not analyzed")
      InfoRow("Unique Face Appearances", clip.uniqueFaceAppearanceCount.map { "\($0) estimated locally" } ?? "Not analyzed")
      InfoRow("Sound", clip.audioHealth?.summary ?? (clip.hasAudio == false ? "No sound track" : "Not analyzed"))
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
      InfoRow("Face Visibility", analysisValue(clip.faceVisibilityScore, suffix: clip.lowFaceVisibility ? " — Low Face Visibility" : ""))
      InfoRow("Sampled Frames", clip.sampledFrameCount.map(String.init) ?? "Not analyzed")
      TagCloud(tags: analysisBadges(for: clip))
      HStack {
        Button("Analyze This Clip") { vm.analyzeSelectedClip() }
        Button("Reanalyze This Clip") { vm.analyzeSelectedClip() }
      }
      HStack {
        Button("Analyze Visible Clips") { vm.analyzeVisibleClips() }
        Button("Analyze All Clips") { vm.analyzeLocally(mode: .fast) }
      }
      Text("Local analysis is offline and may flag intentionally soft, dark, or moving shots as possible issues.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    inspectorCard("Automatic Tags", systemImage: "sparkles") {
      TagCloud(tags: clip.automaticTags)
    }

    inspectorCard("Paths", systemImage: "folder") {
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
          .foregroundStyle(.red)
      }
    }
  }

  private func analysisValue(_ value: Double?, suffix: String = "") -> String {
    guard let value else { return "Not analyzed" }
    return String(format: "%.0f / 100%@", value, suffix)
  }

  private func whiteBalanceLabel(_ clip: Clip) -> String {
    guard let kelvin = clip.whiteBalanceKelvin else { return "Unavailable" }
    let confidence = clip.whiteBalanceConfidence ?? 0
    let level = confidence >= 70 ? "High" : confidence >= 45 ? "Medium" : "Low"
    let prefix = clip.whiteBalanceSource == "cameraMetadata" ? "" : "Approx. "
    return "\(prefix)\(kelvin)K, \(level) Confidence"
  }

  private func exposureLabel(_ clip: Clip) -> String {
    if (clip.brightnessScore ?? 50) < 25 { return " — Dark Clip" }
    if (clip.brightnessScore ?? 50) > 82 { return " — Bright Clip" }
    return " — Balanced Exposure"
  }

  private func analysisBadges(for clip: Clip) -> [String] {
    [
      clip.focusWarning ? "Possibly Out of Focus" : nil,
      clip.stabilityScore == nil ? nil : (clip.possiblyShaky ? "Possibly Shaky" : "Stable"),
      clip.hasFaces ? "Faces" : nil,
      clip.possibleGroupShot ? "Group Shot" : nil,
      (clip.brightnessScore ?? 50) > 82 ? "Bright Clip" : nil,
      (clip.contrastScore ?? 100) < 18 ? "Low Contrast" : nil,
      clip.whiteBalanceKelvin == nil ? nil : "Approx. WB"
    ].compactMap { $0 }
  }

  private func inspectorCard<Content: View>(
    _ title: String,
    systemImage: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    CardContainer {
      VStack(alignment: .leading, spacing: 10) {
        Label(title, systemImage: systemImage)
          .font(.headline)
        content()
      }
    }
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
