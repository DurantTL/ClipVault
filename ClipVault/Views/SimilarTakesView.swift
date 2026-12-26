import SwiftUI

/// Compare repeated takes side by side and keep the best one.
struct SimilarTakesView: View {
  @ObservedObject var vm: LibraryViewModel
  @Environment(\.dismiss) private var dismiss
  @StateObject private var player = PlayerViewModel()
  @State private var groupID: UUID?
  @State private var playingID: UUID?
  /// Ratings before the last "mark the others", so it can be undone.
  @State private var undo: (group: UUID, ratings: [UUID: Int])?

  var body: some View {
    let groups = TakeGrouping.groups(in: vm.project)
    let suggestions = vm.project.suggestions()
    let selected = groups.first { $0.id == groupID } ?? groups.first
    VStack(spacing: 0) {
      header(groups)
      Divider()
      if let selected {
        HStack(spacing: 0) {
          list(groups, selected: selected)
          Divider()
          detail(selected, suggestions: suggestions)
        }
      } else {
        ContentUnavailableView(
          "No similar takes found", systemImage: "rectangle.stack",
          description: Text(
            vm.clipsNeedingAnalysis.isEmpty
              ? "Nothing here looks like the same shot recorded more than once."
              : "Check the clips first. Then takes that look alike and were recorded close together appear here."))
      }
    }
    .frame(minWidth: 1000, idealWidth: 1120, minHeight: 660, idealHeight: 760)
    .buttonStyle(.brandSecondary)
    .background(Color.brandPage)
    .onDisappear { player.stop() }
    .onChange(of: selected?.id) { play(nil) }
  }

  private func header(_ groups: [TakeGroup]) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Similar takes").font(.brand(28))
        Text(
          groups.isEmpty
            ? "Found by comparing pictures on this Mac."
            : "\(groups.count) group\(groups.count == 1 ? "" : "s"), found by comparing pictures on this Mac. Nothing is hidden or removed."
        )
        .foregroundStyle(.secondary)
      }
      Spacer()
      if vm.isAnalyzing {
        ProgressView().controlSize(.small)
        Button("Stop") { vm.cancelAnalysis() }
      } else if !vm.clipsNeedingAnalysis.isEmpty {
        let count = vm.clipsNeedingAnalysis.count
        Button("Check \(count) Clip\(count == 1 ? "" : "s")") { vm.checkPictures(ids: vm.clipsNeedingAnalysis) }
      }
      if !vm.project.separatedClipIDs.isEmpty {
        Button("Restore Separated Clips") { vm.setSeparatedClips([]) }
      }
      Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
    }
    .padding(18)
  }

  private func list(_ groups: [TakeGroup], selected: TakeGroup) -> some View {
    ScrollView {
      LazyVStack(spacing: 8) {
        ForEach(groups) { group in
          let first = clip(group.clipIDs[0])
          Button { groupID = group.id } label: {
            HStack(spacing: 10) {
              ClipThumbnail(url: first.flatMap { vm.existingThumbnailURL(for: $0) })
                .frame(width: 80, height: 45)
                .clipShape(RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous))
              VStack(alignment: .leading, spacing: 2) {
                Text("\(group.clipIDs.count) takes").bold()
                Text(first?.effectiveShotTime?.formatted(date: .omitted, time: .shortened) ?? "")
                  .foregroundStyle(.secondary)
              }
              Spacer()
              if group.clipIDs.contains(where: { clip($0)?.cullStatus == .keep }) {
                Image(systemName: "checkmark.circle.fill")
                  .foregroundStyle(Color.brandText)
                  .accessibilityLabel("Has a keeper")
              }
            }
            .padding(8)
            .background(
              group.id == selected.id ? Color.brandPale : .clear,
              in: RoundedRectangle(cornerRadius: BrandRadius.control, style: .continuous))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(12)
    }
    .frame(width: 240)
  }

  private func detail(_ group: TakeGroup, suggestions: [UUID: ClipSuggestion]) -> some View {
    let takes = group.clipIDs.compactMap(clip)
    let pick = group.suggestedPick(in: vm.project, suggestions: suggestions)
    let hasKeeper = takes.contains { $0.cullStatus == .keep }
    let undecided = takes.filter { $0.cullStatus == .unrated }
    return VStack(spacing: 14) {
      ZStack {
        RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous).fill(.black)
        if player.player == nil {
          Text("Choose a take below to play it").foregroundStyle(.white)
        } else {
          AVPlayerViewRepresented(player: player.player).clipShape(RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
        }
      }
      .frame(minHeight: 240, maxHeight: .infinity)
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: 12) {
          ForEach(Array(takes.enumerated()), id: \.element.id) { index, take in
            card(take, number: index + 1, isPick: take.id == pick, suggestion: suggestions[take.id])
          }
        }
        .padding(4)
      }
      HStack(spacing: 10) {
        if hasKeeper, !undecided.isEmpty {
          Text("The other \(undecided.count) without a rating:")
          Button("Mark Maybe") { mark(undecided, 3, group: group) }
          Button("Mark Reject") { mark(undecided, 1, group: group) }
        } else if !hasKeeper {
          Text("Keep a take to mark the others in one step.").foregroundStyle(.secondary)
        }
        if let undo, undo.group == group.id {
          Button("Undo") {
            vm.applyRatings(undo.ratings)
            self.undo = nil
          }
        }
        Spacer()
        Button("These Are Not Takes") {
          vm.setSeparatedClips(vm.project.separatedClipIDs + group.clipIDs)
        }
        .help("Stop grouping these clips. Nothing else about them changes.")
      }
    }
    .padding(18)
  }

  private func card(_ take: Clip, number: Int, isPick: Bool, suggestion: ClipSuggestion?) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Button { play(take) } label: {
        ClipThumbnail(url: vm.existingThumbnailURL(for: take))
          .frame(width: 200, height: 112)
          .clipShape(RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous)
              .strokeBorder(playingID == take.id ? Color.brandText : .clear, lineWidth: 3))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Play take \(number), \(take.currentFilename)")
      HStack {
        Text("Take \(number)").font(.headline)
        if isPick { Text("Suggested").font(.caption.bold()).foregroundStyle(Color.brandText) }
        Spacer()
        StatusBadge(status: take.cullStatus)
      }
      Text([take.currentFilename, take.duration.map(ClipSuggestion.clock)].compactMap { $0 }.joined(separator: ", "))
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
      if let suggestion {
        Text(suggestion.reason).font(.callout).fixedSize(horizontal: false, vertical: true)
      }
      if let problem = take.soundProblem {
        Label(problem, systemImage: "speaker.slash").font(.callout).foregroundStyle(Color.brandWarning)
      }
      HStack {
        Button("Keep") { vm.applyRatings([take.id: max(4, take.rating)]) }
          .buttonStyle(.brand)
          .disabled(take.cullStatus == .keep)
        Button("Not a Take") { vm.setSeparatedClips(vm.project.separatedClipIDs + [take.id]) }
          .help("Take this clip out of the group. The clip itself is not changed.")
      }
    }
    .frame(width: 200, alignment: .leading)
    .padding(10)
    .background(Color.brandPage, in: RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous).strokeBorder(Color.brandLine))
  }

  private func clip(_ id: UUID) -> Clip? { vm.project.clips.first { $0.id == id } }

  private func mark(_ clips: [Clip], _ rating: Int, group: TakeGroup) {
    undo = (group.id, Dictionary(clips.map { ($0.id, $0.rating) }, uniquingKeysWith: { first, _ in first }))
    vm.applyRatings(Dictionary(clips.map { ($0.id, rating) }, uniquingKeysWith: { first, _ in first }))
  }

  private func play(_ take: Clip?) {
    playingID = take?.id
    guard let take, let url = vm.resolvedMediaURL(for: take) else {
      player.stop()
      return
    }
    player.load(url: url, clip: take)
    player.player?.play()
  }
}
