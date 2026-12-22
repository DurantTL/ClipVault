import Foundation

/// Shares one project with an outside AI app through a plain folder the user
/// chooses. The app only writes text, and still pictures if the user allows it;
/// it never shares video. Nothing comes back automatically: the user pastes the
/// assistant's answer, reviews it, and accepts what they want.
struct AssistantFolderService {
  static let markerName = ".clipvault-assistant"

  struct SharedClip: Codable, Equatable {
    var name: String
    var durationSeconds: Double?
    var resolution: String?
    var framesPerSecond: Double?
    var recorded: Date?
    var camera: String?
    var status: String
    var stars: Int
    var tags: [String]
    var notes: String?
    var sharpness: Double?
    var steadiness: Double?
    var faces: Int?
    var sound: String?
    var suggestedStars: Int?
    var suggestionReason: String?
    var bestPart: String?
    var still: String?
  }

  struct SharedProject: Codable {
    var project: String
    var updated: Date
    var clips: [SharedClip]
  }

  /// Creates or updates `<folder>/<project name>`. An existing folder is only
  /// reused when this app made it for the same project.
  func write(
    project: ClipVaultProject, to folder: URL, includeStills: Bool, stillURL: (Clip) -> URL?
  ) throws -> URL {
    let fm = FileManager.default
    var target = folder.appendingPathComponent(
      try SafeFilename.validatedComponent(project.name, label: "Project name"), isDirectory: true)
    let marker = project.id.uuidString
    if fm.fileExists(atPath: target.path), !owns(target, marker: marker) {
      let name = target.lastPathComponent
      var index = 1
      repeat {
        target = folder.appendingPathComponent("\(name)_\(index)", isDirectory: true)
        index += 1
      } while fm.fileExists(atPath: target.path) && !owns(target, marker: marker)
    }
    try SafeFilename.assertContained(target, in: folder)
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    try Data(marker.utf8).write(to: target.appendingPathComponent(Self.markerName))

    // Rebuilt every time, so pictures disappear again when sharing them is off.
    let stills = target.appendingPathComponent("Stills", isDirectory: true)
    try? fm.removeItem(at: stills)
    if includeStills { try fm.createDirectory(at: stills, withIntermediateDirectories: true) }

    let suggestions = project.suggestions()
    var shared: [SharedClip] = []
    for clip in project.clips where clip.copyStatus == .copied || clip.verificationStatus == .verified {
      var still: String?
      if includeStills, let source = stillURL(clip), fm.fileExists(atPath: source.path) {
        let destination = SafeFilename.uniqueURL(
          for: stills.appendingPathComponent(clip.currentFilename).appendingPathExtension("jpg"))
        if (try? fm.copyItem(at: source, to: destination)) != nil { still = "Stills/\(destination.lastPathComponent)" }
      }
      let suggestion = suggestions[clip.id]
      shared.append(
        SharedClip(
          name: clip.currentFilename,
          durationSeconds: clip.duration,
          resolution: clip.width.flatMap { width in clip.height.map { "\(width)x\($0)" } },
          framesPerSecond: clip.frameRate,
          recorded: clip.effectiveShotTime,
          camera: clip.cameraLabel.isEmpty ? nil : clip.cameraLabel,
          status: clip.cullStatus.label,
          stars: clip.rating,
          tags: clip.productionTags,
          notes: clip.customNotes.isEmpty ? nil : clip.customNotes,
          sharpness: clip.sharpnessScore.map { $0.rounded() },
          steadiness: clip.steadinessScore.map { $0.rounded() },
          faces: clip.maxFaceCount,
          sound: clip.audioHealth?.summary,
          suggestedStars: suggestion?.stars,
          suggestionReason: suggestion?.reason,
          bestPart: suggestion?.bestPartText,
          still: still))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(SharedProject(project: project.name, updated: Date(), clips: shared))
      .write(to: target.appendingPathComponent("clips.json"), options: .atomic)
    try Data(Self.instructions(project: project.name).utf8)
      .write(to: target.appendingPathComponent("Read me first.txt"), options: .atomic)
    return target
  }

  private func owns(_ folder: URL, marker: String) -> Bool {
    (try? String(contentsOf: folder.appendingPathComponent(Self.markerName), encoding: .utf8)) == marker
  }

  static func instructions(project: String) -> String {
    """
    This folder describes the video project "\(project)" from \(AppBrand.appName).

    clips.json lists every clip. "stars" is the person's own rating: 0 is not rated, 1 is reject,
    2-3 is maybe, 4-5 is keep. "suggestedStars" comes from automatic picture checks and can be wrong.
    The Stills folder, if there is one, holds one picture per clip. The videos are not included.

    To suggest changes, answer with one line per clip in exactly this form and nothing else:

    C0001.MP4 | 4 | Tag one, Tag two | Short reason

    Use a number from 1 to 5, or leave the stars empty to suggest only tags. Only suggest clips that are
    listed in clips.json. The person will paste your answer into \(AppBrand.appName) and choose what to accept.
    """
  }
}

/// One change an outside assistant proposed.
struct AssistantSuggestion: Identifiable, Equatable {
  var id: UUID { clipID }
  var clipID: UUID
  var clipName: String
  var stars: Int?
  var tags: [String]
  var reason: String

  /// Reads `name | stars | tags | reason` lines. Anything else is ignored, and
  /// so are names that match no clip or more than one.
  static func parse(_ text: String, clips: [Clip]) -> [AssistantSuggestion] {
    let byName = Dictionary(grouping: clips) { $0.currentFilename.lowercased() }
    var result: [AssistantSuggestion] = []
    for line in text.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "|-*•`")))
      let fields = trimmed.split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
      guard fields.count >= 2,
        let matches = byName[fields[0].trimmingCharacters(in: CharacterSet(charactersIn: "`*\"")).lowercased()],
        matches.count == 1, let clip = matches.first,
        !result.contains(where: { $0.clipID == clip.id })
      else { continue }
      let stars = Int(fields[1]).flatMap { (1...5).contains($0) ? $0 : nil }
      let tags = (fields.count > 2 ? fields[2] : "").split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && $0.count <= 40 }
      guard stars != nil || !tags.isEmpty else { continue }
      result.append(
        AssistantSuggestion(
          clipID: clip.id, clipName: clip.currentFilename, stars: stars, tags: Array(tags.prefix(10)),
          reason: fields.count > 3 ? String(fields[3].prefix(300)) : ""))
    }
    return result
  }
}
