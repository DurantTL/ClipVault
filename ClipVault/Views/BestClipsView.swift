import SwiftUI

/// A short list of clips to look at first, chosen from the local checks.
struct BestClipsView: View {
  @ObservedObject var vm: LibraryViewModel
  @Environment(\.dismiss) private var dismiss
  @AppStorage("bestClipsCount") private var count = 10
  /// The project as it was when the list was made, so keeping a clip here does
  /// not reorder the list under the pointer.
  @State private var base: ClipVaultProject?
  @State private var picks: [BestClipPick] = []
  @State private var passedOver: Set<UUID> = []
  @State private var before: [UUID: Int] = [:]

  private var unchecked: [UUID] { vm.clipsNeedingAnalysis }

  var body: some View {
    let clips = Dictionary(vm.project.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 14) {
        header(clips)
        if picks.isEmpty {
          ContentUnavailableView(
            unchecked.isEmpty ? "No clip stands out" : "Check the clips first", systemImage: "trophy",
            description: Text(
              unchecked.isEmpty
                ? "Every clip was rejected, passed over, or scored low on what matters for this project."
                : "\(AppBrand.appName) has to look at the clips before it can recommend any.")
          )
          .frame(maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVStack(spacing: 10) {
              ForEach(Array(picks.enumerated()), id: \.element.id) { index, pick in
                if let clip = clips[pick.clipID] { row(index + 1, pick, clip) }
              }
            }
          }
        }
        if !passedOver.isEmpty {
          Button("Bring Back \(passedOver.count) Passed Over") {
            passedOver = []
            choose()
          }
        }
      }
      .padding(22)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      RatingPrioritiesPanel(
        vm: vm,
        note: "Change these and the list updates. It judges how well a clip was filmed, not what happens in it, so a key moment can be missing.")
    }
    .frame(minWidth: 960, idealWidth: 1080, minHeight: 620, idealHeight: 720)
    .buttonStyle(.brandSecondary)
    .background(Color.brandPage)
    .onAppear { start() }
    .onChange(of: count) { choose() }
    .onChange(of: vm.project.ratingPriorities) { choose() }
    .onChange(of: vm.isAnalyzing) { if !vm.isAnalyzing { start() } }
  }

  private func start() {
    base = vm.project
    choose()
  }

  private func choose() {
    guard var project = base else { return }
    project.ratingPriorities = vm.project.ratingPriorities
    picks = BestClips.picks(in: project, count: count, excluding: passedOver)
  }

  private func header(_ clips: [UUID: Clip]) -> some View {
    // Clips the user already rated are left alone; each has its own button.
    let unrated = picks.compactMap { clips[$0.clipID] }.filter { $0.rating == 0 && $0.cullStatus == .unrated }
    return HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Best clips").font(.brand(28))
        Text(status).foregroundStyle(.secondary)
      }
      Spacer()
      BrandMenu(title: "Top \(count)", size: .regular) {
        Picker("Show", selection: $count) {
          ForEach([5, 10, 20], id: \.self) { Text("Top \($0)").tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      if vm.isAnalyzing {
        ProgressView().controlSize(.small)
        Button("Stop") { vm.cancelAnalysis() }
      } else if !unchecked.isEmpty {
        Button("Check \(unchecked.count) Clip\(unchecked.count == 1 ? "" : "s")") { vm.checkPictures(ids: unchecked) }
      }
      if !unrated.isEmpty {
        Button("Keep All \(unrated.count)") { keep(unrated) }.buttonStyle(.brand)
      }
      Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
    }
  }

  private var status: String {
    if vm.isAnalyzing { return "Checking clips. The list updates when it is done." }
    if picks.isEmpty { return "Nothing to recommend yet." }
    if !unchecked.isEmpty { return "\(unchecked.count) clip\(unchecked.count == 1 ? " has" : "s have") not been checked, so a good one may be missing." }
    return "One from each group of similar takes. Nothing is rated until you choose."
  }

  private func row(_ rank: Int, _ pick: BestClipPick, _ clip: Clip) -> some View {
    HStack(spacing: 16) {
      Text("\(rank)")
        .font(.brand(24))
        .foregroundStyle(Color.brandText)
        .frame(width: 34)
      ClipThumbnail(url: vm.existingThumbnailURL(for: clip))
        .frame(width: 160, height: 90)
        .clipShape(RoundedRectangle(cornerRadius: BrandRadius.picture, style: .continuous))
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 10) {
          Text(clip.currentFilename).font(.headline).lineLimit(1).truncationMode(.middle)
          StatusBadge(status: clip.cullStatus)
        }
        Text(pick.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let problem = clip.soundProblem {
          Label("Sound: \(problem)", systemImage: "speaker.slash").font(.callout).foregroundStyle(Color.brandWarning)
        }
        Button(pick.suggestion.bestPartText ?? "Play", systemImage: "play.fill") {
          dismiss()
          vm.play(clip, from: pick.suggestion.bestPart?.lowerBound ?? 0)
        }
        .buttonStyle(.brandLink)
      }
      Spacer(minLength: 8)
      if let rating = before[clip.id] {
        Label("Kept", systemImage: "checkmark").foregroundStyle(Color.brandText)
        Button("Undo") {
          vm.applyRatings([clip.id: rating])
          before[clip.id] = nil
        }
      } else {
        if clip.cullStatus != .keep {
          Button("Keep") { keep([clip]) }.buttonStyle(.brand)
        }
        Button("Not This One") {
          passedOver.insert(clip.id)
          choose()
        }
        .help("Take it off this list and show the next best. The clip and its rating are not changed.")
      }
    }
    .padding(12)
    .background(Color.brandPage, in: RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: BrandRadius.card, style: .continuous).strokeBorder(Color.brandLine))
  }

  private func keep(_ clips: [Clip]) {
    var ratings: [UUID: Int] = [:]
    for clip in clips {
      before[clip.id] = clip.rating
      ratings[clip.id] = max(4, clip.rating, picks.first { $0.clipID == clip.id }?.suggestion.stars ?? 0)
    }
    vm.applyRatings(ratings)
  }
}
