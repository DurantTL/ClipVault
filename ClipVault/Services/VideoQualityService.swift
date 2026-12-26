import AVFoundation
import Foundation

/// Picture measurements for one part of a clip. Scores run 0–100. A score is nil
/// when the picture gave nothing to measure, such as a blank wall.
struct VideoSection: Codable, Equatable, Sendable {
  var start: Double
  var end: Double
  var sharpness: Double?
  var steadiness: Double?
  /// Average brightness, 0 (black) to 1 (white).
  var brightness: Double
  /// Share of the picture that is pure black or pure white, 0 to 1.
  var clipped: Double
  /// Overall camera movement, 0–100. A smooth pan is high here and still steady.
  var movement: Double = 0

  /// `typicalBrightness` is the usual level for the shoot, so a shoot that is
  /// dark on purpose is not marked down clip after clip.
  func light(typicalBrightness: Double? = nil) -> Double {
    func score(around target: Double) -> Double {
      max(0, 100 - max(0, abs(brightness - target) - 0.12) * 350)
    }
    let absolute = max(0, score(around: 0.45) - clipped * 120)
    guard let typicalBrightness else { return absolute }
    return max(absolute, score(around: typicalBrightness))
  }
}

/// One 8-bit brightness plane of a video frame.
struct LumaPlane {
  let base: UnsafePointer<UInt8>
  let width: Int
  let height: Int
  let bytesPerRow: Int
}

/// Measurements on raw brightness data. Free of AVFoundation so they can be
/// tested on pictures with known blur and movement.
enum FrameMath {
  static func brightness(_ plane: LumaPlane) -> (average: Double, clipped: Double) {
    let step = max(1, plane.width / 320)
    var sum = 0
    var count = 0
    var clipped = 0
    for y in stride(from: 0, to: plane.height, by: step) {
      let row = plane.base + y * plane.bytesPerRow
      for x in stride(from: 0, to: plane.width, by: step) {
        let value = Int(row[x])
        sum += value
        count += 1
        if value <= 4 || value >= 251 { clipped += 1 }
      }
    }
    guard count > 0 else { return (0, 1) }
    return (Double(sum) / Double(count) / 255, Double(clipped) / Double(count))
  }

  /// Sharpness from the picture's own detail at (near) full resolution.
  ///
  /// Compares brightness change over a very short distance with change over a
  /// longer one. A crisp edge changes at once; a soft one changes gradually. The
  /// ratio does not depend on contrast or lighting. The sharpest quarter of the
  /// picture decides, so a sharp subject on a soft background counts as sharp.
  static func sharpness(_ plane: LumaPlane) -> Double? {
    let near = plane.width >= 3000 ? 2 : 1
    let far = near * 4
    let tile = 96 * near
    let columns = min(8, plane.width / (tile + far))
    let rows = min(6, plane.height / (tile + far))
    guard columns > 0, rows > 0 else { return nil }
    var ratios: [Double] = []
    for row in 0..<rows {
      for column in 0..<columns {
        let originX = (plane.width - tile - far) * (2 * column + 1) / (2 * columns)
        let originY = (plane.height - tile - far) * (2 * row + 1) / (2 * rows)
        var short = 0
        var long = 0
        var count = 0
        for y in stride(from: originY, to: originY + tile, by: 2) {
          let line = plane.base + y * plane.bytesPerRow
          for x in originX..<(originX + tile) {
            let value = Int(line[x])
            let across = Int(line[x + near]) - value
            let farAcross = Int(line[x + far]) - value
            let down = Int(line[x + near * plane.bytesPerRow]) - value
            let farDown = Int(line[x + far * plane.bytesPerRow]) - value
            short += across * across + down * down
            long += farAcross * farAcross + farDown * farDown
            count += 2
          }
        }
        // Flat areas only contain noise, which would read as very sharp.
        guard Double(long) / Double(count) > 60 else { continue }
        ratios.append(Double(short) / Double(long))
      }
    }
    guard ratios.count >= 2 else { return nil }
    ratios.sort(by: >)
    let best = ratios.prefix(max(1, ratios.count / 4))
    let ratio = best.reduce(0, +) / Double(best.count)
    return min(100, max(0, (ratio - 0.0625) / 0.0625 * 100))
  }

  /// Brightness summed along columns and along rows. Shifting the picture shifts
  /// these, so comparing them between frames gives the camera's movement.
  struct Profiles {
    var across: [Double]
    var down: [Double]
    /// Width of one profile step as a share of the picture's width.
    var unit: Double
  }

  static func profiles(_ plane: LumaPlane) -> Profiles {
    let bin = max(1, plane.width / 480)
    let across = plane.width / bin
    let down = plane.height / bin
    var columns = [Int](repeating: 0, count: across)
    var rows = [Int](repeating: 0, count: down)
    for y in stride(from: 0, to: down * bin, by: max(1, bin)) {
      let line = plane.base + y * plane.bytesPerRow
      var rowSum = 0
      for column in 0..<across {
        let value = Int(line[column * bin + bin / 2])
        columns[column] += value
        rowSum += value
      }
      rows[y / bin] += rowSum
    }
    return Profiles(
      across: columns.map { Double($0) / Double(max(1, down)) },
      down: rows.map { Double($0) / Double(max(1, across)) },
      unit: Double(bin) / Double(plane.width))
  }

  /// Distance the content moved between two profiles, in profile steps. Works on
  /// differences between neighbors, so a change in lighting is not movement.
  static func shift(from first: [Double], to second: [Double]) -> Double? {
    let count = min(first.count, second.count) - 1
    guard count > 40 else { return nil }
    let a = (0..<count).map { first[$0 + 1] - first[$0] }
    let b = (0..<count).map { second[$0 + 1] - second[$0] }
    let detail = a.reduce(0) { $0 + $1 * $1 } / Double(count)
    guard detail > 0.02 else { return nil }
    let reach = min(count / 4, 32)
    var errors: [Double] = []
    for offset in -reach...reach {
      var sum = 0.0
      var used = 0
      for index in max(0, -offset)..<min(count, count - offset) {
        let difference = a[index] - b[index + offset]
        sum += difference * difference
        used += 1
      }
      errors.append(sum / Double(max(1, used)))
    }
    guard let best = errors.indices.min(by: { errors[$0] < errors[$1] }) else { return nil }
    var position = Double(best - reach)
    if best > 0, best < errors.count - 1 {
      let left = errors[best - 1]
      let right = errors[best + 1]
      let bend = left - 2 * errors[best] + right
      if bend > 0 { position += 0.5 * (left - right) / bend }
    }
    return position
  }

  /// Steadiness from movement between back-to-back frames. Only changes in speed
  /// or direction count, so a smooth pan stays steady and a wobble does not.
  static func steadiness(of frames: [Profiles], interval: Double) -> (steadiness: Double, movement: Double)? {
    guard frames.count >= 5, interval > 0 else { return nil }
    var steps: [(x: Double, y: Double)] = []
    for (previous, next) in zip(frames, frames.dropFirst()) {
      let x = shift(from: previous.across, to: next.across)
      let y = shift(from: previous.down, to: next.down)
      guard x != nil || y != nil else { return nil }
      steps.append(((x ?? 0) * next.unit * 1000, (y ?? 0) * next.unit * 1000))
    }
    let changes = zip(steps, steps.dropFirst()).map { pow($1.x - $0.x, 2) + pow($1.y - $0.y, 2) }
    let perFrame = (changes.reduce(0, +) / Double(changes.count)).squareRoot()
    // Expressed as thousandths of the picture width at 30 frames per second.
    let wobble = perFrame * pow((1.0 / 30) / interval, 2)
    let speed = steps.map { ($0.x * $0.x + $0.y * $0.y).squareRoot() }.reduce(0, +) / Double(steps.count)
    return (
      min(100, max(0, 100 - (wobble - 0.6) / 3.4 * 100)),
      min(100, speed * ((1.0 / 30) / interval) * 6)
    )
  }
}

/// Measures parts of a copied clip from short runs of consecutive frames.
struct VideoQualityService {
  /// How many parts of a clip are checked in each mode.
  static func sectionCount(mode: LocalAnalysisMode, duration: Double) -> Int {
    var limit = 4
    var spacing = 5.0
    switch mode {
    case .off: return 0
    case .fast: break
    case .balanced: limit = 12
    case .detailed:
      limit = 30
      spacing = 3
    }
    return max(1, min(limit, Int(duration / spacing)))
  }

  func sections(for url: URL, mode: LocalAnalysisMode, duration: Double) async throws -> [VideoSection] {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let rate = Double(try await track.load(.nominalFrameRate))
    let count = Self.sectionCount(mode: mode, duration: duration)
    let length = duration / Double(max(count, 1))
    var sections: [VideoSection] = []
    for index in 0..<count {
      try Task.checkCancellation()
      let start = Double(index) * length
      if let section = try measure(
        asset: asset, track: track, frameRate: rate > 0 ? rate : 30, start: start, end: start + length) {
        sections.append(section)
      }
    }
    return sections
  }

  private func measure(
    asset: AVAsset, track: AVAssetTrack, frameRate: Double, start: Double, end: Double
  ) throws -> VideoSection? {
    let window = min(0.6, end - start)
    let from = (start + end - window) / 2
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(
      start: CMTime(seconds: from, preferredTimescale: 6000),
      duration: CMTime(seconds: window, preferredTimescale: 6000))
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
      ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { return nil }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    defer { reader.cancelReading() }

    // High frame rates are thinned to about 30 per second, so the same wobble
    // scores the same whatever the camera was set to.
    let every = max(1, Int((frameRate / 30).rounded()))
    var profiles: [FrameMath.Profiles] = []
    var sharpness: [Double] = []
    var brightness: [(average: Double, clipped: Double)] = []
    var index = 0
    var more = true
    while more {
      autoreleasepool {
        guard let sample = output.copyNextSampleBuffer() else {
          more = false
          return
        }
        defer { index += 1 }
        guard index % every == 0, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return }
        let plane = LumaPlane(
          base: UnsafePointer(address.assumingMemoryBound(to: UInt8.self)),
          width: CVPixelBufferGetWidthOfPlane(buffer, 0),
          height: CVPixelBufferGetHeightOfPlane(buffer, 0),
          bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
        if profiles.count % 6 == 0 {
          if let value = FrameMath.sharpness(plane) { sharpness.append(value) }
          brightness.append(FrameMath.brightness(plane))
        }
        profiles.append(FrameMath.profiles(plane))
      }
    }
    if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
    guard !brightness.isEmpty else { return nil }
    let motion = FrameMath.steadiness(of: profiles, interval: Double(every) / frameRate)
    return VideoSection(
      start: start, end: end,
      sharpness: sharpness.isEmpty ? nil : sharpness.reduce(0, +) / Double(sharpness.count),
      steadiness: motion?.steadiness,
      brightness: brightness.map(\.average).reduce(0, +) / Double(brightness.count),
      clipped: brightness.map(\.clipped).reduce(0, +) / Double(brightness.count),
      movement: motion?.movement ?? 0)
  }
}

// MARK: - From measurements to a suggestion

/// What the user cares about in this project. Saved with the project.
struct RatingPriorities: Codable, Equatable {
  var sharp = true
  var steady = true
  var light = true
  var faces = true
  /// Off unless chosen: this is mainly about the picture.
  var sound = false

  init(sharp: Bool = true, steady: Bool = true, light: Bool = true, faces: Bool = true, sound: Bool = false) {
    self.sharp = sharp
    self.steady = steady
    self.light = light
    self.faces = faces
    self.sound = sound
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    sharp = try c.decodeIfPresent(Bool.self, forKey: .sharp) ?? true
    steady = try c.decodeIfPresent(Bool.self, forKey: .steady) ?? true
    light = try c.decodeIfPresent(Bool.self, forKey: .light) ?? true
    faces = try c.decodeIfPresent(Bool.self, forKey: .faces) ?? true
    sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? false
  }
}

/// Advice only. Nothing here is applied until the user accepts it.
struct ClipSuggestion: Equatable {
  var stars: Int
  var quality: Double
  var strengths: [String]
  var concerns: [String]
  var bestPart: ClosedRange<Double>?
  /// Every check in plain words, including ones left out of the rating.
  var findings: [ClipFinding] = []

  var reason: String {
    var parts: [String] = []
    if !strengths.isEmpty { parts.append("Good: \(strengths.joined(separator: ", ")).") }
    if !concerns.isEmpty { parts.append("Check: \(concerns.joined(separator: ", ")).") }
    return parts.isEmpty ? "Average on everything checked." : parts.joined(separator: " ")
  }

  var bestPartText: String? {
    bestPart.map { "Best part: \(Self.clock($0.lowerBound)) to \(Self.clock($0.upperBound))" }
  }

  static func clock(_ seconds: Double) -> String {
    let value = Int(seconds.rounded())
    return value >= 3600
      ? String(format: "%d:%02d:%02d", value / 3600, value % 3600 / 60, value % 60)
      : String(format: "%d:%02d", value / 60, value % 60)
  }

  static func stars(forQuality quality: Double) -> Int {
    switch quality {
    case 78...: return 5
    case 62..<78: return 4
    case 45..<62: return 3
    case 30..<45: return 2
    default: return 1
    }
  }
}

extension Clip {
  /// Average that leans toward the clip's better half, so one bad moment does
  /// not sink a good clip.
  private static func clipScore(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted(by: >)
    let top = sorted.prefix((sorted.count + 1) / 2)
    return 0.7 * top.reduce(0, +) / Double(top.count) + 0.3 * sorted.reduce(0, +) / Double(sorted.count)
  }

  var sharpnessScore: Double? { Self.clipScore(sections.compactMap(\.sharpness)) }
  var steadinessScore: Double? { Self.clipScore(sections.compactMap(\.steadiness)) }

  static let currentAnalysisVersion = 2

  /// Analyzed by an earlier version, which did not make all of today's checks.
  var needsNewAnalysis: Bool { analysisStatus == .complete && analysisVersion < Self.currentAnalysisVersion }

  /// What is wrong with the sound, or nil when nothing is or it was not checked.
  var soundProblem: String? {
    guard let audioHealth, !audioHealth.problems.isEmpty else { return nil }
    return audioHealth.summary
  }

  private var soundScore: Double? {
    if let audioHealth { return audioHealth.channels.isEmpty ? nil : audioHealth.score }
    return hasAudio == false ? 0 : nil
  }

  func suggestion(
    priorities: RatingPriorities = RatingPriorities(), typicalBrightness: Double? = nil
  ) -> ClipSuggestion? {
    guard analysisStatus == .complete, !sections.isEmpty else { return nil }
    let sharp = sharpnessScore
    let steady = steadinessScore
    let light = Self.clipScore(sections.map { $0.light(typicalBrightness: typicalBrightness) })
    var parts: [(score: Double, weight: Double)] = []
    if priorities.sharp, let sharp { parts.append((sharp, 0.40)) }
    if priorities.steady, let steady { parts.append((steady, 0.35)) }
    if priorities.light, let light { parts.append((light, 0.25)) }
    // A shot without people is not a bad shot, so no faces counts as neutral.
    if priorities.faces { parts.append((hasFaces ? max(50, faceVisibilityScore ?? 50) : 50, 0.10)) }
    if priorities.sound, let sound = soundScore { parts.append((sound, 0.30)) }
    let weight = parts.reduce(0) { $0 + $1.weight }
    guard weight > 0 else { return nil }
    let quality = parts.reduce(0) { $0 + $1.score * $1.weight } / weight

    var strengths: [String] = []
    var concerns: [String] = []
    func note(_ on: Bool, _ score: Double?, good: String, bad: String) {
      guard on, let score else { return }
      if score >= 70 { strengths.append(good) } else if score < 40 { concerns.append(bad) }
    }
    note(priorities.sharp, sharp, good: "sharp picture", bad: "soft focus")
    note(priorities.steady, steady, good: "steady camera", bad: "shaky camera")
    let average = sections.map(\.brightness).reduce(0, +) / Double(sections.count)
    note(priorities.light, light, good: "good light", bad: average < 0.45 ? "too dark" : "too bright")
    if priorities.faces, hasFaces, (faceVisibilityScore ?? 0) >= 60 { strengths.append("faces easy to see") }

    note(priorities.sound, soundScore, good: "clear sound", bad: "sound problem")

    let findings = ClipFinding.sorted([
      .judged("Focus", icon: "camera.metering.spot", score: sharp, good: "Sharp", fair: "Usable", problem: "Soft"),
      .judged("Camera", icon: "video", score: steady, good: "Steady", fair: "Some movement", problem: "Shaky"),
      .judged(
        "Light", icon: "sun.max", score: light, good: "Good", fair: "Acceptable",
        problem: average < 0.45 ? "Too dark" : "Too bright"),
      faceFinding, soundFinding,
    ])

    let unusable = priorities.sharp && priorities.steady && (sharp ?? 100) < 30 && (steady ?? 100) < 30
    return ClipSuggestion(
      stars: unusable ? 1 : ClipSuggestion.stars(forQuality: quality),
      quality: quality, strengths: strengths, concerns: concerns,
      bestPart: bestPart(priorities: priorities, typicalBrightness: typicalBrightness), findings: findings)
  }

  /// The longest run of good parts. Nil for short clips, for clips that are
  /// equally good throughout, and when no part is good.
  private func bestPart(priorities: RatingPriorities, typicalBrightness: Double?) -> ClosedRange<Double>? {
    guard sections.count >= 3 else { return nil }
    let scores = sections.map { section -> Double in
      var parts: [(Double, Double)] = []
      if priorities.sharp, let value = section.sharpness { parts.append((value, 0.40)) }
      if priorities.steady, let value = section.steadiness { parts.append((value, 0.35)) }
      if priorities.light { parts.append((section.light(typicalBrightness: typicalBrightness), 0.25)) }
      let weight = parts.reduce(0) { $0 + $1.1 }
      return weight > 0 ? parts.reduce(0) { $0 + $1.0 * $1.1 } / weight : 0
    }
    guard let top = scores.max(), top >= 55 else { return nil }
    let floor = max(55, top - 12)
    var best: Range<Int>?
    var start: Int?
    for index in 0...scores.count {
      if index < scores.count, scores[index] >= floor {
        if start == nil { start = index }
      } else if let first = start {
        if best == nil || index - first > best!.count { best = first..<index }
        start = nil
      }
    }
    guard let best, best.count < sections.count else { return nil }
    return sections[best.lowerBound].start...sections[best.upperBound - 1].end
  }
}

extension ClipVaultProject {
  /// Suggestions for every analyzed clip, comparing brightness within each
  /// camera and day.
  func suggestions() -> [UUID: ClipSuggestion] {
    func shoot(_ clip: Clip) -> String {
      let day = clip.effectiveShotTime.map { Calendar.current.startOfDay(for: $0).timeIntervalSince1970 } ?? 0
      return "\(day)|\(clip.cameraLabel)"
    }
    let analyzed = clips.filter { !$0.sections.isEmpty }
    let typical = Dictionary(grouping: analyzed, by: shoot).compactMapValues { group -> Double? in
      guard group.count >= 4 else { return nil }
      return group.map { $0.sections.map(\.brightness).reduce(0, +) / Double($0.sections.count) }
        .sorted()[group.count / 2]
    }
    var result: [UUID: ClipSuggestion] = [:]
    for clip in analyzed {
      result[clip.id] = clip.suggestion(
        priorities: ratingPriorities ?? RatingPriorities(), typicalBrightness: typical[shoot(clip)])
    }
    return result
  }
}
