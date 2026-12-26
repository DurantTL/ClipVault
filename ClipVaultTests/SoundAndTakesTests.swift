import AVFoundation
import XCTest

@testable import SlateBox

final class SoundAndTakesTests: XCTestCase {
  private func tone(_ level: Float, seconds: Double = 1, rate: Double = 48_000) -> [Float] {
    (0..<Int(seconds * rate)).map { level * Float(sin(2 * .pi * 440 * Double($0) / rate)) }
  }

  private func channel(_ samples: [Float]) -> AudioHealth.Channel {
    var meter = AudioMeter(sampleRate: 48_000)
    for sample in samples { meter.add(sample) }
    return meter.finish()
  }

  private func health(_ channels: [[Float]]) -> AudioHealth {
    AudioHealth(channels: channels.map(channel), checkedSeconds: 1)
  }

  // MARK: - Sound

  func testNormalSoundHasNoProblems() {
    let normal = health([tone(0.25), tone(0.2)])
    XCTAssertEqual(normal.problems, [])
    XCTAssertEqual(normal.summary, "Good level on both channels")
    XCTAssertEqual(normal.channels[0].peak, -12, accuracy: 0.5)
    XCTAssertEqual(health([tone(1.0)]).problems, [], "Full level without flattening is not distortion")
  }

  func testFaultsAreFound() {
    let silence = [Float](repeating: 0, count: 48_000)
    XCTAssertEqual(health([silence, silence]).problems, [.silent])
    XCTAssertEqual(health([tone(0.25), silence]).problems, [.missingChannel(2)])
    XCTAssertEqual(health([tone(0.25), silence]).summary, "Right channel is silent")
    XCTAssertEqual(health([tone(0.005)]).problems, [.veryQuiet])
    XCTAssertEqual(health([tone(3).map { min(1, max(-1, $0)) }]).problems, [.distorted(at: nil)])
    XCTAssertEqual(health([tone(0.25, seconds: 0.1) + silence]).problems, [.mostlySilent])
  }

  func testUnusedThirdAndFourthChannelsAreNormal() {
    let silence = [Float](repeating: 0, count: 48_000)
    XCTAssertEqual(health([tone(0.25), tone(0.25), silence, silence]).problems, [])
  }

  func testCheckingASoundFileFindsTheSilentChannel() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sound-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let samples = tone(0.25, seconds: 2)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
    buffer.frameLength = AVAudioFrameCount(samples.count)
    let data = try XCTUnwrap(buffer.floatChannelData)
    for (index, sample) in samples.enumerated() {
      data[0][index] = sample
      data[1][index] = 0
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)

    let result = try await AudioHealthService().check(url: url, mode: .fast, duration: 2)
    let health = try XCTUnwrap(result)
    XCTAssertEqual(health.channels.count, 2)
    XCTAssertEqual(health.problems, [.missingChannel(2)])
  }

  func testSoundOnlyChangesTheSuggestionWhenItCounts() throws {
    var clip = makeClip("A.MP4", minute: 0)
    clip.analysisStatus = .complete
    clip.analysisVersion = Clip.currentAnalysisVersion
    clip.sections = [
      VideoSection(start: 0, end: 10, sharpness: 90, steadiness: 90, brightness: 0.45, clipped: 0)
    ]
    clip.audioHealth = health([[Float](repeating: 0, count: 48_000)])
    XCTAssertNotNil(clip.soundProblem)
    XCTAssertEqual(clip.suggestion()?.stars, 5)
    let counted = try XCTUnwrap(clip.suggestion(priorities: RatingPriorities(sound: true)))
    XCTAssertLessThan(counted.stars, 5)
    XCTAssertTrue(counted.concerns.contains("sound problem"))
  }

  func testPrioritiesSavedBeforeSoundWasAddedStillOpen() throws {
    let old = Data(#"{"sharp":true,"steady":false,"light":true,"faces":true}"#.utf8)
    let decoded = try JSONDecoder().decode(RatingPriorities.self, from: old)
    XCTAssertFalse(decoded.steady)
    XCTAssertFalse(decoded.sound)
  }

  // MARK: - Similar takes

  private let start = Date(timeIntervalSince1970: 1_700_000_000)

  private func makeClip(_ name: String, minute: Double, look: [Float] = [1, 0, 0, 0], seconds: Double = 30) -> Clip {
    var clip = Clip(
      originalSourcePath: "/Volumes/CARD/\(name)", originalFilename: name, currentPath: "/tmp/\(name)",
      currentFilename: name, relativePath: name, fileSize: 10,
      createdAt: start.addingTimeInterval(minute * 60))
    clip.copyStatus = .copied
    clip.duration = seconds
    clip.look = ClipLook.pack(look)
    return clip
  }

  private func groups(_ clips: [Clip], separated: [UUID] = []) -> [[String]] {
    var project = ClipVaultProject(name: "T", projectFolderPath: "/tmp", clips: clips)
    project.separatedClipIDs = separated
    return TakeGrouping.groups(in: project).map { group in
      group.clipIDs.compactMap { id in clips.first { $0.id == id }?.currentFilename }
    }
  }

  func testAlikeClipsRecordedCloseTogetherAreGrouped() {
    let clips = [
      makeClip("A2", minute: 2, look: [1, 0.1, 0, 0]),
      makeClip("A1", minute: 0),
      makeClip("A3", minute: 4, look: [1, 0, 0.1, 0]),
      makeClip("B1", minute: 6, look: [0, 1, 0, 0]),
      makeClip("LATER", minute: 60),
    ]
    XCTAssertEqual(groups(clips), [["A1", "A2", "A3"]])
  }

  func testAFalseStartNeedsACloserMatch() {
    let full = makeClip("FULL", minute: 1, seconds: 60)
    let close = makeClip("CLOSE", minute: 0, look: [1, 0.1, 0, 0], seconds: 4)
    let loose = makeClip("LOOSE", minute: 0, look: [1, 0.52, 0, 0], seconds: 4)
    XCTAssertEqual(groups([close, full]), [["CLOSE", "FULL"]])
    XCTAssertEqual(groups([loose, full]), [])
  }

  func testOtherCamerasUncheckedAndSeparatedClipsStayOut() {
    let first = makeClip("A1", minute: 0)
    let second = makeClip("A2", minute: 1)
    var otherCamera = makeClip("B1", minute: 1)
    otherCamera.cameraLabel = "B-Cam"
    var unchecked = makeClip("A3", minute: 2)
    unchecked.look = nil
    XCTAssertEqual(groups([first, second, otherCamera, unchecked]), [["A1", "A2"]])
    XCTAssertEqual(groups([first, second], separated: [second.id]), [])
  }

  func testSuggestedPickPrefersTheUsersOwnRating() throws {
    func graded(_ name: String, _ minute: Double, _ score: Double) -> Clip {
      var clip = makeClip(name, minute: minute)
      clip.analysisStatus = .complete
      clip.analysisVersion = Clip.currentAnalysisVersion
      clip.sections = [
        VideoSection(start: 0, end: 30, sharpness: score, steadiness: score, brightness: 0.45, clipped: 0)
      ]
      return clip
    }
    var project = ClipVaultProject(
      name: "T", projectFolderPath: "/tmp", clips: [graded("A1", 0, 50), graded("A2", 1, 90)])
    let group = try XCTUnwrap(TakeGrouping.groups(in: project).first)
    XCTAssertEqual(group.suggestedPick(in: project, suggestions: project.suggestions()), project.clips[1].id)
    project.clips[0].applyRating(5)
    XCTAssertEqual(group.suggestedPick(in: project, suggestions: project.suggestions()), project.clips[0].id)
  }

  // MARK: - Best clips and findings

  private func filmed(_ name: String, minute: Double, _ score: Double, look: [Float]) -> Clip {
    var clip = makeClip(name, minute: minute, look: look)
    clip.analysisStatus = .complete
    clip.analysisVersion = Clip.currentAnalysisVersion
    clip.sections = [
      VideoSection(start: 0, end: 30, sharpness: score, steadiness: score, brightness: 0.45, clipped: 0)
    ]
    return clip
  }

  private func bestNames(_ clips: [Clip], count: Int = 10, excluding: Set<UUID> = []) -> [String] {
    let project = ClipVaultProject(name: "T", projectFolderPath: "/tmp", clips: clips)
    return BestClips.picks(in: project, count: count, excluding: excluding).compactMap { pick in
      clips.first { $0.id == pick.clipID }?.currentFilename
    }
  }

  func testBestClipsTakesOneFromEachGroupAndSkipsWeakClips() {
    let clips = [
      filmed("TAKE1", minute: 0, 80, look: [1, 0, 0, 0]),
      filmed("TAKE2", minute: 1, 90, look: [1, 0, 0, 0]),
      filmed("OTHER", minute: 60, 70, look: [0, 1, 0, 0]),
      filmed("WEAK", minute: 120, 5, look: [0, 0, 1, 0]),
      makeClip("UNCHECKED", minute: 180),
    ]
    XCTAssertEqual(bestNames(clips), ["TAKE2", "OTHER"])
    XCTAssertEqual(bestNames(clips, count: 1), ["TAKE2"])
    XCTAssertEqual(bestNames(clips, excluding: [clips[1].id]), ["TAKE1", "OTHER"])
  }

  func testBestClipsFollowsTheUsersDecisions() {
    var clips = [
      filmed("TAKE1", minute: 0, 60, look: [1, 0, 0, 0]),
      filmed("TAKE2", minute: 1, 95, look: [1, 0, 0, 0]),
      filmed("OTHER", minute: 60, 90, look: [0, 1, 0, 0]),
    ]
    clips[0].applyRating(4)
    clips[2].applyRating(1)
    XCTAssertEqual(bestNames(clips), ["TAKE1"])
  }

  func testBestClipsPrefersADifferentShotOverALookAlike() {
    let clips = [
      filmed("FIRST", minute: 0, 90, look: [1, 0, 0, 0]),
      filmed("ALIKE", minute: 60, 88, look: [1, 0, 0, 0]),
      filmed("DIFFERENT", minute: 120, 84, look: [0, 1, 0, 0]),
    ]
    XCTAssertEqual(bestNames(clips), ["FIRST", "DIFFERENT", "ALIKE"])
  }

  func testFindingsListProblemsFirst() throws {
    var clip = filmed("A", minute: 0, 90, look: [1, 0, 0, 0])
    clip.sections[0].steadiness = 10
    clip.hasAudio = false
    let findings = try XCTUnwrap(clip.suggestion()).findings
    XCTAssertEqual(findings.map(\.title), ["Camera", "Focus", "Light", "Faces", "Sound"])
    XCTAssertEqual(findings.first?.text, "Shaky")
    XCTAssertEqual(findings.last?.text, "No sound track")
  }

  func testSmallFacesInWideAndCrowdShotsAreNotAProblem() throws {
    func faces(_ count: Int, small: Bool, score: Double) throws -> (ClipFinding, ClipSuggestion) {
      var clip = filmed("A", minute: 0, 90, look: [1, 0, 0, 0])
      clip.hasFaces = true
      clip.maxFaceCount = count
      clip.lowFaceVisibility = small
      clip.faceVisibilityScore = score
      let suggestion = try XCTUnwrap(clip.suggestion())
      return (try XCTUnwrap(suggestion.findings.first { $0.title == "Faces" }), suggestion)
    }
    let (crowd, crowdSuggestion) = try faces(9, small: true, score: 100)
    XCTAssertEqual(crowd.text, "Group shot")
    XCTAssertEqual(crowd.level, .notJudged)
    XCTAssertFalse(crowdSuggestion.strengths.contains("faces easy to see"), "Many tiny faces are not easy to see")
    XCTAssertEqual(try faces(4, small: false, score: 52).0.text, "Group shot")
    let (wide, wideSuggestion) = try faces(1, small: true, score: 20)
    XCTAssertEqual(wide.text, "Small, wide shot")
    XCTAssertEqual(wide.level, .notJudged)
    XCTAssertEqual(
      wideSuggestion.quality, try XCTUnwrap(filmed("B", minute: 0, 90, look: [1, 0, 0, 0]).suggestion()).quality,
      accuracy: 0.001, "A wide shot counts the same as a shot without people")
    XCTAssertEqual(try faces(1, small: false, score: 80).0.level, .good)
  }

  func testOldFaceWarningTagIsReplaced() {
    var clip = makeClip("A", minute: 0)
    clip.hasFaces = true
    clip.lowFaceVisibility = true
    clip.automaticTags = ["Low Face Visibility"]
    let tags = LocalAnalysisService().tags(for: clip)
    XCTAssertFalse(tags.contains("Low Face Visibility"))
    XCTAssertTrue(tags.contains("Small Faces"))
  }

  func testNewResultsSurviveSaving() throws {
    var clip = makeClip("A1", minute: 0)
    clip.audioHealth = health([tone(0.25)])
    clip.analysisVersion = Clip.currentAnalysisVersion
    var project = ClipVaultProject(name: "T", projectFolderPath: "/tmp", clips: [clip])
    project.separatedClipIDs = [clip.id]
    let decoded = try JSONDecoder().decode(ClipVaultProject.self, from: JSONEncoder().encode(project))
    XCTAssertEqual(decoded.clips[0].audioHealth, clip.audioHealth)
    XCTAssertEqual(decoded.clips[0].look, clip.look)
    XCTAssertEqual(decoded.clips[0].analysisVersion, Clip.currentAnalysisVersion)
    XCTAssertEqual(decoded.separatedClipIDs, [clip.id])
  }
}
