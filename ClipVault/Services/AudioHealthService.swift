import AVFoundation
import Foundation

/// Sound measurements from short stretches of a copied clip. Levels are in
/// dBFS: 0 is the loudest a file can hold, and quieter is more negative.
struct AudioHealth: Codable, Equatable, Sendable {
  struct Channel: Codable, Equatable, Sendable {
    var peak: Double
    /// Average level of the parts that are not silent.
    var average: Double
    /// Share of the checked sound that is silent, 0 to 1.
    var silentShare: Double
    /// Places where the sound hit the limit and was cut flat.
    var distortions: Int
  }

  var channels: [Channel]
  var checkedSeconds: Double
  /// Start of the first checked stretch with distortion.
  var distortedAt: Double?

  static let silence = -60.0

  enum Problem: Equatable {
    case silent
    case mostlySilent
    case veryQuiet
    case distorted(at: Double?)
    case missingChannel(Int)

    var text: String {
      switch self {
      case .silent: return "no sound was recorded"
      case .mostlySilent: return "mostly silent"
      case .veryQuiet: return "very quiet"
      case .distorted(let time):
        return "distorted" + (time.map { " near \(ClipSuggestion.clock($0))" } ?? "")
      case .missingChannel(1): return "left channel is silent"
      case .missingChannel(2): return "right channel is silent"
      case .missingChannel(let number): return "channel \(number) is silent"
      }
    }

    var tag: String {
      switch self {
      case .silent, .mostlySilent: return "Mostly Silent"
      case .veryQuiet: return "Very Low Audio"
      case .distorted: return "Possible Clipping"
      case .missingChannel: return "Missing Channel"
      }
    }
  }

  static let tags: Set<String> = ["Mostly Silent", "Very Low Audio", "Possible Clipping", "Missing Channel"]

  private static func isSilent(_ channel: Channel) -> Bool { channel.peak < -50 }

  var problems: [Problem] {
    guard !channels.isEmpty else { return [] }
    let working = channels.filter { !Self.isSilent($0) }
    guard let loudest = working.max(by: { $0.average < $1.average }) else { return [.silent] }
    var result: [Problem] = []
    if working.allSatisfy({ $0.silentShare > 0.8 }) { result.append(.mostlySilent) }
    if loudest.average < -42 { result.append(.veryQuiet) }
    if working.contains(where: { $0.distortions >= 3 }) { result.append(.distorted(at: distortedAt)) }
    // Cameras often record four channels with only two in use, so an empty
    // channel is only a problem in the main left and right pair.
    for index in channels.indices.prefix(2) where channels.count > 1 && Self.isSilent(channels[index]) {
      result.append(.missingChannel(index + 1))
    }
    return result
  }

  /// "Good level on both channels", or what is wrong.
  var summary: String {
    guard !channels.isEmpty else { return "Could not be checked" }
    let found = problems
    guard found.isEmpty else {
      let text = found.map(\.text).joined(separator: ", ")
      return text.prefix(1).uppercased() + text.dropFirst()
    }
    switch channels.count {
    case 1: return "Good level"
    case 2: return "Good level on both channels"
    default: return "Good level"
    }
  }

  /// 0–100, only used when the project counts sound toward ratings.
  var score: Double {
    problems.reduce(100) { score, problem in
      switch problem {
      case .silent: return min(score, 5)
      case .mostlySilent, .distorted: return min(score, 30)
      case .veryQuiet, .missingChannel: return min(score, 45)
      }
    }
  }
}

/// Measurements on raw samples, separate from file reading so they can be
/// tested on sound with known faults.
struct AudioMeter {
  private var peak: Float = 0
  private var windowSum: Double = 0
  private var windowCount = 0
  private var loudSum: Double = 0
  private var loudWindows = 0
  private var windows = 0
  private var flatRun = 0
  private(set) var distortions = 0
  private let windowSize: Int

  init(sampleRate: Double) { windowSize = max(1, Int(sampleRate / 10)) }

  mutating func add(_ sample: Float) {
    let level = abs(sample)
    if level > peak { peak = level }
    // One sample at the limit is normal; several in a row means it was cut off.
    if level >= 0.999 {
      flatRun += 1
      if flatRun == 4 { distortions += 1 }
    } else {
      flatRun = 0
    }
    windowSum += Double(sample) * Double(sample)
    windowCount += 1
    if windowCount == windowSize { closeWindow() }
  }

  private mutating func closeWindow() {
    guard windowCount > 0 else { return }
    let mean = windowSum / Double(windowCount)
    windows += 1
    if Self.decibels(mean.squareRoot()) > AudioHealth.silence {
      loudWindows += 1
      loudSum += mean
    }
    windowSum = 0
    windowCount = 0
  }

  mutating func finish() -> AudioHealth.Channel {
    closeWindow()
    return AudioHealth.Channel(
      peak: Self.decibels(Double(peak)),
      average: loudWindows == 0 ? -120 : Self.decibels((loudSum / Double(loudWindows)).squareRoot()),
      silentShare: windows == 0 ? 1 : 1 - Double(loudWindows) / Double(windows),
      distortions: distortions)
  }

  static func decibels(_ level: Double) -> Double { level <= 0.000_001 ? -120 : 20 * log10(level) }
}

struct AudioHealthService {
  /// Nil when the clip has no sound track.
  func check(url: URL, mode: LocalAnalysisMode, duration: Double) async throws -> AudioHealth? {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    guard !tracks.isEmpty else { return nil }
    let count = max(1, VideoQualityService.sectionCount(mode: mode, duration: duration))
    let length = duration / Double(count)
    let window = min(length, mode == .detailed ? 8 : mode == .balanced ? 5 : 3)

    var channels: [AudioHealth.Channel] = []
    var distortedAt: Double?
    var checked = 0.0
    for (trackIndex, track) in tracks.enumerated() {
      guard let format = try await track.load(.formatDescriptions).first,
        let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
        description.mChannelsPerFrame > 0
      else { continue }
      let channelCount = Int(description.mChannelsPerFrame)
      var meters = (0..<channelCount).map { _ in
        AudioMeter(sampleRate: description.mSampleRate > 0 ? description.mSampleRate : 48_000)
      }
      for index in 0..<count {
        try Task.checkCancellation()
        let start = Double(index) * length + (length - window) / 2
        let before = meters.reduce(0) { $0 + $1.distortions }
        try read(asset: asset, track: track, channels: channelCount, start: start, length: window, into: &meters)
        if meters.reduce(0, { $0 + $1.distortions }) > before {
          distortedAt = min(distortedAt ?? start, start)
        }
        if trackIndex == 0 { checked += window }
      }
      for index in meters.indices { channels.append(meters[index].finish()) }
    }
    return AudioHealth(channels: channels, checkedSeconds: checked, distortedAt: distortedAt)
  }

  private func read(
    asset: AVAsset, track: AVAssetTrack, channels: Int, start: Double, length: Double,
    into meters: inout [AudioMeter]
  ) throws {
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(
      start: CMTime(seconds: start, preferredTimescale: 48_000),
      duration: CMTime(seconds: length, preferredTimescale: 48_000))
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw CocoaError(.fileReadUnknown) }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    defer { reader.cancelReading() }
    var more = true
    while more {
      autoreleasepool {
        guard let sample = output.copyNextSampleBuffer() else {
          more = false
          return
        }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var bytes = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
        let status = bytes.withUnsafeMutableBytes { buffer in
          CMBlockBufferCopyDataBytes(
            block, atOffset: 0, dataLength: buffer.count, destination: buffer.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return }
        for index in 0..<(bytes.count / channels) {
          for channel in 0..<channels { meters[channel].add(bytes[index * channels + channel]) }
        }
      }
    }
    if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
  }
}
