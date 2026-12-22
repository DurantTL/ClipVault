import CoreGraphics
import Foundation
import Vision

/// A compact description of what a clip looks like, made on this Mac by Apple's
/// Vision framework. It is only good for asking how alike two pictures are.
enum ClipLook {
  static func make(from image: CGImage) -> Data? {
    let request = VNGenerateImageFeaturePrintRequest()
    guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
      let print = request.results?.first, print.elementType == .float
    else { return nil }
    let values = print.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    return pack(values)
  }

  /// One byte per value keeps project files small. Only the direction matters
  /// for comparing, so scaling by the largest value loses nothing important.
  static func pack(_ values: [Float]) -> Data? {
    guard let largest = values.map(abs).max(), largest > 0 else { return nil }
    return Data(values.map { UInt8(bitPattern: Int8(($0 / largest * 127).rounded())) })
  }

  /// 1 for the same picture, near 0 for unrelated ones. Nil when either is
  /// missing or they were made by different versions.
  static func similarity(_ first: Data?, _ second: Data?) -> Double? {
    guard let first, let second, !first.isEmpty, first.count == second.count else { return nil }
    var product = 0
    var a = 0
    var b = 0
    for (x, y) in zip(first, second) {
      let left = Int(Int8(bitPattern: x))
      let right = Int(Int8(bitPattern: y))
      product += left * right
      a += left * left
      b += right * right
    }
    guard a > 0, b > 0 else { return nil }
    return Double(product) / (Double(a).squareRoot() * Double(b).squareRoot())
  }
}

/// Clips that look like repeated tries at the same shot, in recording order.
struct TakeGroup: Identifiable, Equatable {
  var clipIDs: [UUID]
  var id: UUID { clipIDs[0] }
}

/// Grouping only changes how clips are shown. It never hides, rates, moves or
/// removes one.
enum TakeGrouping {
  /// Longest pause between two tries at the same shot.
  static let longestPause: TimeInterval = 10 * 60

  static func groups(in project: ClipVaultProject) -> [TakeGroup] {
    let separated = Set(project.separatedClipIDs)
    let clips = project.clips.filter {
      !separated.contains($0.id) && $0.look != nil && $0.effectiveShotTime != nil
    }
    var result: [TakeGroup] = []
    for (_, sameCamera) in Dictionary(grouping: clips, by: { "\($0.cameraLabel)|\($0.cardVolumeName ?? "")" }) {
      let ordered = sameCamera.sorted {
        ($0.effectiveShotTime!, $0.currentFilename) < ($1.effectiveShotTime!, $1.currentFilename)
      }
      var current: [Clip] = []
      func close() {
        if current.count > 1 { result.append(TakeGroup(clipIDs: current.map(\.id))) }
        current = []
      }
      for clip in ordered {
        if let previous = current.last, !isAnotherTake(clip, after: previous, first: current[0]) { close() }
        current.append(clip)
      }
      close()
    }
    let times = Dictionary(clips.map { ($0.id, $0.effectiveShotTime!) }, uniquingKeysWith: { first, _ in first })
    return result.sorted { times[$0.id]! < times[$1.id]! }
  }

  /// Compared with the first take as well as the previous one, so a slow change
  /// of scene does not chain unrelated shots together.
  private static func isAnotherTake(_ clip: Clip, after previous: Clip, first: Clip) -> Bool {
    let end = previous.effectiveShotTime!.addingTimeInterval(previous.duration ?? 0)
    guard clip.effectiveShotTime!.timeIntervalSince(end) <= longestPause,
      let toPrevious = ClipLook.similarity(clip.look, previous.look),
      let toFirst = ClipLook.similarity(clip.look, first.look)
    else { return false }
    // Very different lengths are often a false start, but need a closer match.
    let lengths = [clip.duration ?? 0, previous.duration ?? 0].sorted()
    let needed = lengths[1] > 0 && lengths[0] / lengths[1] >= 0.5 ? 0.85 : 0.92
    return min(toPrevious, toFirst) >= needed
  }
}

extension TakeGroup {
  /// The take to look at first: the user's own highest rating, or else the best
  /// suggestion. Nil when nothing sets one apart.
  func suggestedPick(in project: ClipVaultProject, suggestions: [UUID: ClipSuggestion]) -> UUID? {
    let clips = project.clips.filter { clipIDs.contains($0.id) }
    if let rated = clips.filter({ $0.rating >= 4 }).max(by: { $0.rating < $1.rating }) { return rated.id }
    let scored = clips.compactMap { clip in suggestions[clip.id].map { (clip.id, $0.quality) } }
      .sorted { $0.1 > $1.1 }
    guard let best = scored.first, scored.count > 1, best.1 - scored[1].1 >= 3 else { return nil }
    return best.0
  }
}
