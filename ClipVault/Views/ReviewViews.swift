import AVKit
import SwiftUI

/// How much the app shows. Both use the same project and the same safety rules.
enum ViewMode: String, CaseIterable, Identifiable {
  case simple = "Simple"
  case full = "Full"
  var id: String { rawValue }
  static let storageKey = "viewMode"
}

struct ViewModePicker: View {
  @AppStorage(ViewMode.storageKey) private var modeRaw = ViewMode.simple.rawValue

  var body: some View {
    Picker("View", selection: $modeRaw) {
      ForEach(ViewMode.allCases) { Text($0.rawValue).tag($0.rawValue) }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
    .help("Simple shows only what you need. Full shows every control.")
  }
}

extension Color {
  static let brandTeal = Color(red: 0.043, green: 0.431, blue: 0.416)
}

/// Search across what is known about each clip.
struct LibrarySearchField: View {
  @ObservedObject var vm: LibraryViewModel

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("Find by name, tag, person, place or note", text: $vm.searchText)
        .textFieldStyle(.plain)
        .accessibilityLabel("Find clips")
      if !vm.searchText.isEmpty {
        Button("Clear search", systemImage: "xmark.circle.fill") { vm.searchText = "" }
          .labelStyle(.iconOnly)
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
    .overlay(RoundedRectangle(cornerRadius: 9).stroke(.quaternary))
  }
}

/// Large picture, three decisions and a filmstrip. Used on its own in Simple
/// view, and between the sidebar and inspector in Full view.
struct ReviewView: View {
  @ObservedObject var vm: LibraryViewModel
  var isSimple: Bool
  @StateObject private var player = PlayerViewModel()

  private var clips: [Clip] { vm.filteredClips }
  private var clip: Clip? { clips.first { $0.id == vm.selectedClipID } }
  private var rated: Int { clips.filter { $0.cullStatus != .unrated }.count }

  var body: some View {
    VStack(spacing: 14) {
      header
      picture
      if let clip {
        Text(caption(for: clip))
          .foregroundStyle(.secondary)
        if let problem = clip.soundProblem {
          Label("Sound: \(problem)", systemImage: "speaker.slash").foregroundStyle(.orange)
        }
      }
      decisions
      filmstrip
    }
    .padding(18)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear {
      vm.playsInWindow = true
      load(play: false)
    }
    .onChange(of: vm.selectedClipID) { load(play: true) }
    .onChange(of: vm.playToggle) { player.togglePlayPause() }
    .onChange(of: vm.playRequest) { load(play: true) }
    .onChange(of: vm.previewClip) { if vm.previewClip != nil { player.player?.pause() } }
    .onDisappear {
      vm.playsInWindow = false
      player.stop()
    }
  }

  private var header: some View {
    HStack(spacing: 16) {
      if isSimple { Text("Which clips are good?").font(.title2.bold()) }
      ProgressView(value: Double(rated), total: Double(max(clips.count, 1)))
        .tint(.brandTeal)
        .accessibilityLabel("Clips rated")
      Text(clips.count == rated ? "All rated" : "\(clips.count - rated) left")
        .font(.headline)
        .monospacedDigit()
    }
  }

  @ViewBuilder private var picture: some View {
    ZStack(alignment: .topLeading) {
      RoundedRectangle(cornerRadius: 14).fill(.black)
      if let clip {
        if let message = player.errorMessage ?? (vm.canPreview(clip) ? nil : vm.previewFailureMessage(for: clip)) {
          ContentUnavailableView("Could not preview this clip.", systemImage: "video.slash", description: Text(message))
            .foregroundStyle(.white)
        } else {
          AVPlayerViewRepresented(player: player.player)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        StatusBadge(status: clip.cullStatus).padding(12)
      } else {
        ContentUnavailableView("No clip to show", systemImage: "film", description: Text("Clear the search or filter to see more clips."))
          .foregroundStyle(.white)
      }
    }
    .frame(minHeight: 260, maxHeight: .infinity)
  }

  private var decisions: some View {
    HStack(spacing: 12) {
      decision("Reject", hint: "Skip this one", status: .reject, background: Color.red.opacity(0.16), foreground: .primary)
      decision("Maybe", hint: "Decide later", status: .maybe, background: Color.orange.opacity(0.22), foreground: .primary)
      decision("Keep", hint: "Send to the editor", status: .keep, background: .brandTeal, foreground: .white)
    }
    .frame(maxWidth: 860)
    .disabled(clip == nil)
  }

  private func decision(
    _ title: String, hint: String, status: CullStatus, background: Color, foreground: Color
  ) -> some View {
    Button { vm.decide(status) } label: {
      VStack(spacing: 2) {
        Text(title).font(isSimple ? .title2.bold() : .headline)
        if isSimple { Text(hint).font(.callout) }
      }
      .frame(maxWidth: .infinity, minHeight: isSimple ? 64 : 40)
      .foregroundStyle(foreground)
      .background(background, in: RoundedRectangle(cornerRadius: 12))
      .contentShape(RoundedRectangle(cornerRadius: 12))
    }
    .buttonStyle(.plain)
  }

  private var filmstrip: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 10) {
          ForEach(clips) { item in
            Button { vm.select(item) } label: { FilmstripItem(clip: item, vm: vm) }
              .buttonStyle(.plain)
              .id(item.id)
              .onAppear { vm.queueThumbnailGenerationIfNeeded(for: item) }
          }
        }
        .padding(4)
      }
      .frame(height: 96)
      .onChange(of: vm.selectedClipID) { _, id in
        if let id { proxy.scrollTo(id, anchor: .center) }
      }
    }
  }

  private func caption(for clip: Clip) -> String {
    let position = clips.firstIndex { $0.id == clip.id }.map { "Clip \($0 + 1) of \(clips.count)" } ?? ""
    let length = clip.duration.map { "\(ClipSuggestion.clock($0)) long" }
    return [position, clip.currentFilename, length].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
  }

  private func load(play: Bool) {
    guard let clip, vm.canPreview(clip), let url = vm.resolvedMediaURL(for: clip) else {
      player.stop()
      return
    }
    player.load(url: url, clip: clip)
    player.preload(urls: vm.previewNeighborURLs(for: clip))
    if let start = vm.takePreviewStart() { player.seek(to: start) }
    if play { player.player?.play() }
  }
}

private struct FilmstripItem: View {
  let clip: Clip
  @ObservedObject var vm: LibraryViewModel

  var body: some View {
    let selected = vm.selectedClipID == clip.id
    VStack(spacing: 4) {
      ClipThumbnail(url: vm.existingThumbnailURL(for: clip))
        .frame(width: 104, height: 59)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
          RoundedRectangle(cornerRadius: 7)
            .stroke(selected ? Color.brandTeal : .clear, lineWidth: 3))
      Text(clip.cullStatus.label)
        .font(.caption.bold())
        .foregroundStyle(clip.cullStatus == .unrated ? Color.secondary : .primary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(clip.currentFilename), \(clip.cullStatus.label)")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct ClipThumbnail: View {
  let url: URL?

  var body: some View {
    if let url, let image = ThumbnailImageCache.shared.image(for: url) {
      Color.black.overlay(Image(nsImage: image).resizable().scaledToFill()).clipped()
    } else {
      ZStack {
        Rectangle().fill(.quaternary)
        Image(systemName: "video").foregroundStyle(.secondary)
      }
    }
  }
}
