import Foundation

/// One clip to look at first, with the reasons for choosing it.
struct BestClipPick: Identifiable, Equatable {
  var clipID: UUID
  var suggestion: ClipSuggestion
  /// How many similar takes it was chosen from, counting itself.
  var takeCount: Int
  var isAlreadyKept: Bool
  var id: UUID { clipID }

  var reason: String {
    var parts: [String] = []
    if isAlreadyKept { parts.append("You already kept this one.") }
    if takeCount > 1 { parts.append("Picked from \(takeCount) similar takes.") }
    parts.append(suggestion.reason)
    return parts.joined(separator: " ")
  }
}

/// Chooses a short list from the local checks. It only reads the project:
/// nothing is rated, hidden or moved until the user accepts a pick.
///
/// It judges how well a clip was filmed. It does not know what happens in it.
enum BestClips {
  /// Below this a clip is not worth recommending, even if the list stays short.
  static let lowestQuality = 45.0

  static func picks(in project: ClipVaultProject, count: Int, excluding: Set<UUID> = []) -> [BestClipPick] {
    let suggestions = project.suggestions()
    // The user's own decisions come first: a rejected clip is never offered.
    let candidates = project.clips.filter { clip in
      guard let suggestion = suggestions[clip.id], !excluding.contains(clip.id) else { return false }
      return clip.cullStatus != .reject
        && (clip.copyStatus == .copied || clip.verificationStatus == .verified)
        && clip.verificationStatus != .failed
        && (suggestion.quality >= lowestQuality || clip.rating >= 4)
    }
    func score(_ clip: Clip) -> Double {
      let own: Double = clip.rating >= 4 ? 10 : clip.rating > 0 ? -10 : 0
      return (suggestions[clip.id]?.quality ?? 0) + own
    }

    var groupOf: [UUID: TakeGroup] = [:]
    for group in TakeGrouping.groups(in: project) {
      for id in group.clipIDs { groupOf[id] = group }
    }

    // When the user kept a take, that choice stands over a higher score.
    let decided = Set(candidates.filter { $0.cullStatus == .keep }.compactMap { groupOf[$0.id]?.id })

    func isEarlier(_ first: Clip, _ second: Clip) -> Bool {
      let a = first.effectiveShotTime ?? .distantFuture
      let b = second.effectiveShotTime ?? .distantFuture
      return a == b ? first.currentFilename < second.currentFilename : a < b
    }
    // Equal scores keep recording order, so the list does not change by itself.
    var waiting: [(clip: Clip, score: Double, likeness: Double)] = []
    for clip in candidates.sorted(by: isEarlier) {
      if let group = groupOf[clip.id], decided.contains(group.id), clip.cullStatus != .keep { continue }
      waiting.append((clip: clip, score: score(clip), likeness: 0))
    }
    var picks: [BestClipPick] = []
    while picks.count < count, !waiting.isEmpty {
      // A shot that looks like one already chosen has to be clearly better.
      func value(_ index: Int) -> Double {
        waiting[index].score - max(0, waiting[index].likeness - 0.7) / 0.3 * 15
      }
      var best = 0
      for index in waiting.indices where value(index) > value(best) { best = index }
      let chosen = waiting[best].clip
      let group = groupOf[chosen.id]
      picks.append(
        BestClipPick(
          clipID: chosen.id, suggestion: suggestions[chosen.id]!, takeCount: group?.clipIDs.count ?? 1,
          isAlreadyKept: chosen.cullStatus == .keep))
      waiting.removeAll { $0.clip.id == chosen.id || (group != nil && groupOf[$0.clip.id]?.id == group?.id) }
      for index in waiting.indices {
        waiting[index].likeness = max(
          waiting[index].likeness, ClipLook.similarity(waiting[index].clip.look, chosen.look) ?? 0)
      }
    }
    return picks
  }
}

/// One line of the check results, in plain words.
struct ClipFinding: Equatable, Identifiable {
  enum Level: Int { case problem, fair, good, notJudged }

  var title: String
  var icon: String
  var level: Level
  var text: String
  var score: Double?
  /// A second line, such as where the problem is.
  var detail: String?
  /// Another line, for where it is best.
  var goodDetail: String?
  var id: String { title }

  /// Uses the same limits as the reasons given with a suggested rating.
  static func judged(
    _ title: String, icon: String, score: Double?, good: String, fair: String, problem: String
  ) -> ClipFinding {
    guard let score else {
      return ClipFinding(title: title, icon: icon, level: .notJudged, text: "Could not be judged")
    }
    let level: Level = score >= 70 ? .good : score < 40 ? .problem : .fair
    let text = level == .good ? good : level == .problem ? problem : fair
    return ClipFinding(title: title, icon: icon, level: level, text: text, score: score)
  }

  /// Problems first, then the rest in the order they were given.
  static func sorted(_ findings: [ClipFinding]) -> [ClipFinding] {
    findings.enumerated()
      .sorted { ($0.element.level.rawValue, $0.offset) < ($1.element.level.rawValue, $1.offset) }
      .map(\.element)
  }
}

extension Clip {
  var faceFinding: ClipFinding {
    guard hasFaces else {
      return ClipFinding(title: "Faces", icon: "person", level: .notJudged, text: "None found")
    }
    let score = faceVisibilityScore ?? 50
    // The score comes from how large faces are. Small ones are normal in a wide
    // or crowd shot, so they are described and never counted as a problem.
    let easyToSee = score >= 60 && !lowFaceVisibility
    if !easyToSee, (maxFaceCount ?? 0) >= 3 {
      return ClipFinding(title: "Faces", icon: "person.3", level: .notJudged, text: "Group shot")
    }
    if lowFaceVisibility {
      return ClipFinding(title: "Faces", icon: "person", level: .notJudged, text: "Small, wide shot")
    }
    let level: ClipFinding.Level = easyToSee ? .good : .fair
    let text = easyToSee ? "Easy to see" : "Partly visible"
    return ClipFinding(title: "Faces", icon: "person", level: level, text: text, score: faceVisibilityScore)
  }

  var soundFinding: ClipFinding {
    func finding(_ level: ClipFinding.Level, _ text: String, _ score: Double? = nil) -> ClipFinding {
      ClipFinding(title: "Sound", icon: "speaker.wave.2", level: level, text: text, score: score)
    }
    guard let audioHealth else { return finding(.notJudged, hasAudio == false ? "No sound track" : "Not checked") }
    if let problem = soundProblem {
      return finding(.problem, problem, audioHealth.score)
    }
    return audioHealth.channels.isEmpty
      ? finding(.notJudged, "Could not be checked") : finding(.good, "Clear", audioHealth.score)
  }
}
