import SwiftUI

/// Suggested ratings from local picture checks. The user accepts, changes or
/// skips each one; ratings a person already gave are not listed.
struct SuggestedRatingsView: View {
  @ObservedObject var vm: LibraryViewModel
  @Environment(\.dismiss) private var dismiss
  /// Fixed when the view opens, so a clip stays in place after it is rated.
  @State private var clipIDs: [UUID] = []
  @State private var changedStars: [UUID: Int] = [:]
  @State private var handled: [UUID: Outcome] = [:]

  private enum Outcome { case accepted, skipped }

  private var clips: [Clip] {
    let byID = Dictionary(vm.project.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return clipIDs.compactMap { byID[$0] }
  }

  var body: some View {
    let suggestions = vm.project.suggestions()
    let waiting = clips.filter { handled[$0.id] == nil && suggestions[$0.id] != nil }
    let unchecked = clips.filter { ($0.needsNewAnalysis || suggestions[$0.id] == nil) && $0.analysisStatus != .failed }
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 14) {
        header(waiting: waiting, unchecked: unchecked, suggestions: suggestions)
        if clips.isEmpty {
          ContentUnavailableView(
            "Every clip is rated", systemImage: "checkmark.circle",
            description: Text("Suggestions are only made for clips you have not rated yet."))
        } else {
          ScrollView {
            LazyVStack(spacing: 10) {
              ForEach(clips) { clip in
                if let suggestion = suggestions[clip.id] { row(clip, suggestion) }
              }
            }
          }
        }
      }
      .padding(22)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      RatingPrioritiesPanel(
        vm: vm,
        note: "Change these and the suggestions update. They are advice only, and can be wrong about a shot you made soft, dark or shaky on purpose.")
    }
    .frame(minWidth: 960, idealWidth: 1080, minHeight: 620, idealHeight: 720)
    .buttonStyle(.brandSecondary)
    .background(Color.brandPage)
    .onAppear {
      clipIDs = vm.project.clips.filter {
        $0.rating == 0 && $0.cullStatus == .unrated && ($0.copyStatus == .copied || $0.verificationStatus == .verified)
      }.map(\.id)
    }
  }

  private func header(waiting: [Clip], unchecked: [Clip], suggestions: [UUID: ClipSuggestion]) -> some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Suggested ratings").font(.brand(28))
        Text(status(waiting: waiting.count, unchecked: unchecked.count))
          .foregroundStyle(.secondary)
      }
      Spacer()
      if vm.isAnalyzing {
        ProgressView().controlSize(.small)
        Button("Stop") { vm.cancelAnalysis() }
      } else if !unchecked.isEmpty {
        Button("Check \(unchecked.count) Clip\(unchecked.count == 1 ? "" : "s")") {
          vm.checkPictures(ids: unchecked.map(\.id))
        }
      }
      if !waiting.isEmpty {
        Button("Accept All \(waiting.count)") {
          var ratings: [UUID: Int] = [:]
          for clip in waiting { ratings[clip.id] = changedStars[clip.id] ?? suggestions[clip.id]?.stars }
          vm.applyRatings(ratings)
          for clip in waiting { handled[clip.id] = .accepted }
        }
        .buttonStyle(.brand)
      }
      Button("Done") { dismiss() }
        .keyboardShortcut(.defaultAction)
    }
  }

  private func status(waiting: Int, unchecked: Int) -> String {
    if vm.isAnalyzing { return "Checking clips. You can keep working." }
    if unchecked > 0, waiting == 0 { return "Check the clips to get suggestions. Clips you already rated stay as they are." }
    if waiting == 0 { return "Nothing is waiting for you." }
    return "\(waiting) clip\(waiting == 1 ? " is" : "s are") waiting for you. Clips you already rated stay as they are."
  }

  private func row(_ clip: Clip, _ suggestion: ClipSuggestion) -> some View {
    let outcome = handled[clip.id]
    let stars = outcome == .accepted ? clip.rating : changedStars[clip.id] ?? suggestion.stars
    return HStack(spacing: 16) {
      ClipThumbnail(url: vm.existingThumbnailURL(for: clip))
        .frame(width: 160, height: 90)
        .clipShape(RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous))
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 10) {
          Text(clip.currentFilename).font(.headline).lineLimit(1).truncationMode(.middle)
          StatusBadge(status: CullStatus.status(forRating: stars))
        }
        starButtons(clip, stars: stars, locked: outcome != nil)
        Text((changedStars[clip.id] == nil ? "" : "Changed by you. ") + suggestion.reason)
          .font(.callout)
          .foregroundStyle(.secondary)
        if let problem = clip.soundProblem {
          Label("Sound: \(problem)", systemImage: "speaker.slash").font(.callout).foregroundStyle(Color.brandWarning)
        }
        if let best = suggestion.bestPart, let text = suggestion.bestPartText {
          Button(text, systemImage: "play.fill") {
            dismiss()
            vm.play(clip, from: best.lowerBound)
          }
          .buttonStyle(.brandLink)
        }
      }
      Spacer(minLength: 8)
      switch outcome {
      case nil:
        Button("Accept") {
          vm.applyRatings([clip.id: stars])
          handled[clip.id] = .accepted
        }
        .buttonStyle(.brand)
        Button("Skip") { handled[clip.id] = .skipped }
      case .accepted:
        Label("Rated", systemImage: "checkmark").foregroundStyle(Color.brandText)
        Button("Undo") {
          vm.applyRatings([clip.id: 0])
          handled[clip.id] = nil
        }
      case .skipped:
        Text("Skipped").foregroundStyle(.secondary)
        Button("Undo") { handled[clip.id] = nil }
      }
    }
    .padding(12)
    .background(Color.brandPage, in: RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous).strokeBorder(Color.brandLine))
  }

  private func starButtons(_ clip: Clip, stars: Int, locked: Bool) -> some View {
    HStack(spacing: 0) {
      ForEach(1...5, id: \.self) { value in
        Button { changedStars[clip.id] = value } label: {
          Image(systemName: value <= stars ? "star.fill" : "star")
            .font(.title3)
            .foregroundStyle(value <= stars ? Color.brandStar : .brandEdge)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(value) of 5 stars for \(clip.currentFilename)")
      }
    }
    .disabled(locked)
  }
}

/// Which checks count for this project. Shared by Suggested Ratings and Best Clips.
struct RatingPrioritiesPanel: View {
  @ObservedObject var vm: LibraryViewModel
  let note: String

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("What matters for this project?").font(.title3.bold())
      Toggle("Sharp picture", isOn: priority(\.sharp))
      Toggle("Steady camera", isOn: priority(\.steady))
      Toggle("Good light", isOn: priority(\.light))
      Toggle("Faces easy to see", isOn: priority(\.faces))
      Divider()
      Text("Extra").font(.headline)
      Toggle("Clear sound", isOn: priority(\.sound))
      Text(note)
        .font(.callout)
        .foregroundStyle(.secondary)
      Spacer()
      Text("Worked out on this Mac. Nothing was uploaded.")
        .font(.callout)
        .foregroundStyle(.secondary)
    }
    .toggleStyle(.checkbox)
    .padding(22)
    .frame(width: 270, alignment: .leading)
    .frame(maxHeight: .infinity)
    .background(Color.brandPale)
  }

  private func priority(_ keyPath: WritableKeyPath<RatingPriorities, Bool>) -> Binding<Bool> {
    Binding(
      get: { (vm.project.ratingPriorities ?? RatingPriorities())[keyPath: keyPath] },
      set: { value in
        var priorities = vm.project.ratingPriorities ?? RatingPriorities()
        priorities[keyPath: keyPath] = value
        // At least one has to stay on, or there is nothing to suggest from.
        guard priorities.sharp || priorities.steady || priorities.light || priorities.faces || priorities.sound else { return }
        vm.setRatingPriorities(priorities)
      })
  }
}
