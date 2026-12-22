import AVFoundation
import XCTest

@testable import SlateBox

final class VideoQualityTests: XCTestCase {
  private let width = 640
  private let height = 360

  /// A repeatable pattern of gray blocks, optionally moved, blurred or dimmed.
  private func picture(offset: Int = 0, blur: Int = 0, gain: Double = 1) -> [UInt8] {
    func level(_ x: Int, _ y: Int) -> Double {
      let column = Int((Double(x + offset + 960) / 24).rounded(.down))
      let row = y / 24
      let hash = (column &* 73_856_093) ^ (row &* 19_349_663)
      return Double(40 + (abs(hash) / 7) % 170) * gain
    }
    var values = [Double](repeating: 0, count: width * height)
    for y in 0..<height { for x in 0..<width { values[y * width + x] = level(x, y) } }
    if blur > 0 {
      for vertical in [false, true] {
        let source = values
        for y in 0..<height {
          for x in 0..<width {
            var sum = 0.0
            for d in -blur...blur {
              let sx = vertical ? x : min(width - 1, max(0, x + d))
              let sy = vertical ? min(height - 1, max(0, y + d)) : y
              sum += source[sy * width + sx]
            }
            values[y * width + x] = sum / Double(2 * blur + 1)
          }
        }
      }
    }
    return values.map { UInt8(min(255, max(0, $0))) }
  }

  private func measure<T>(_ pixels: [UInt8], _ body: (LumaPlane) -> T) -> T {
    pixels.withUnsafeBufferPointer {
      body(LumaPlane(base: $0.baseAddress!, width: width, height: height, bytesPerRow: width))
    }
  }

  // MARK: - Focus

  func testSharpnessSeparatesCrispFromSoftAndIgnoresLighting() throws {
    let crisp = try XCTUnwrap(measure(picture(), FrameMath.sharpness))
    let dim = try XCTUnwrap(measure(picture(gain: 0.5), FrameMath.sharpness))
    let soft = try XCTUnwrap(measure(picture(blur: 6), FrameMath.sharpness))
    XCTAssertGreaterThan(crisp, 80)
    XCTAssertEqual(crisp, dim, accuracy: 10, "Darker is not softer")
    XCTAssertLessThan(soft, 30)
  }

  func testFlatPictureHasNoSharpness() {
    XCTAssertNil(measure([UInt8](repeating: 120, count: width * height), FrameMath.sharpness))
  }

  // MARK: - Movement

  func testShiftMeasuresMovement() throws {
    let first = measure(picture(), FrameMath.profiles)
    let second = measure(picture(offset: 5), FrameMath.profiles)
    let shift = try XCTUnwrap(FrameMath.shift(from: first.across, to: second.across))
    XCTAssertEqual(abs(shift), 5, accuracy: 0.4)
  }

  private func steadiness(offsets: [Int], gains: [Double]? = nil) throws -> Double {
    let frames = offsets.enumerated().map { index, offset in
      measure(picture(offset: offset, gain: gains?[index] ?? 1), FrameMath.profiles)
    }
    return try XCTUnwrap(FrameMath.steadiness(of: frames, interval: 1.0 / 30)).steadiness
  }

  func testSmoothPanAndChangingLightAreSteadyButWobbleIsNot() throws {
    XCTAssertGreaterThan(try steadiness(offsets: [0, 0, 0, 0, 0, 0, 0]), 95)
    XCTAssertGreaterThan(try steadiness(offsets: [0, 3, 6, 9, 12, 15, 18]), 85)
    XCTAssertGreaterThan(
      try steadiness(offsets: [0, 0, 0, 0, 0, 0], gains: [1, 0.6, 1, 0.6, 1, 0.6]), 85,
      "Flashing light is not camera shake")
    XCTAssertLessThan(try steadiness(offsets: [0, 4, 0, 4, 0, 4, 0]), 20)
  }

  // MARK: - Real video files

  private func makeVideo(_ frames: Int, frame: (Int) -> [UInt8]) async throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("quality-\(UUID().uuidString).mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
      ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for index in 0..<frames {
      while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
      let target = try XCTUnwrap(buffer)
      let pixels = frame(index)
      CVPixelBufferLockBaseAddress(target, [])
      let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(target)).assumingMemoryBound(to: UInt8.self)
      let stride = CVPixelBufferGetBytesPerRow(target)
      for y in 0..<height {
        for x in 0..<width {
          let value = pixels[y * width + x]
          let at = y * stride + x * 4
          base[at] = value
          base[at + 1] = value
          base[at + 2] = value
          base[at + 3] = 255
        }
      }
      CVPixelBufferUnlockBaseAddress(target, [])
      XCTAssertTrue(adaptor.append(target, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
    return url
  }

  func testAnalyzingVideoFilesTellsGoodShakyAndSoftApart() async throws {
    let still = picture()
    let moved = picture(offset: 5)
    let blurred = picture(blur: 6)
    let good = try await makeVideo(30) { _ in still }
    let shaky = try await makeVideo(30) { $0 % 2 == 0 ? still : moved }
    let soft = try await makeVideo(30) { _ in blurred }
    defer { for url in [good, shaky, soft] { try? FileManager.default.removeItem(at: url) } }

    func analyze(_ url: URL) async -> Clip {
      var clip = makeClip(url.lastPathComponent)
      clip.currentPath = url.path
      clip.duration = 1
      clip.automaticTags = ["Possibly Shaky"]
      return await LocalAnalysisService().analyzed(clip, mode: .fast)
    }
    let a = await analyze(good)
    let b = await analyze(shaky)
    let c = await analyze(soft)

    XCTAssertEqual(a.analysisStatus, .complete, a.errorMessage ?? "")
    XCTAssertFalse(a.possiblyShaky)
    XCTAssertFalse(a.focusWarning)
    XCTAssertFalse(a.automaticTags.contains("Possibly Shaky"), "An old wrong tag is cleared")
    XCTAssertTrue(b.possiblyShaky, "steadiness \(b.steadinessScore ?? -1)")
    XCTAssertTrue(c.focusWarning, "sharpness \(c.sharpnessScore ?? -1)")
    let stars = [a, b, c].map { $0.suggestion()?.stars ?? 0 }
    XCTAssertGreaterThan(stars[0], stars[1])
    XCTAssertGreaterThan(stars[0], stars[2])
  }

  // MARK: - Suggestions

  private func makeClip(_ name: String) -> Clip {
    Clip(
      originalSourcePath: "/Volumes/CARD/\(name)", originalFilename: name, currentPath: "/tmp/\(name)",
      currentFilename: name, relativePath: name, fileSize: 10)
  }

  private func section(
    _ index: Int, sharp: Double = 90, steady: Double = 90, brightness: Double = 0.45
  ) -> VideoSection {
    VideoSection(
      start: Double(index) * 10, end: Double(index + 1) * 10, sharpness: sharp, steadiness: steady,
      brightness: brightness, clipped: 0)
  }

  private func analyzed(_ name: String, _ sections: [VideoSection]) -> Clip {
    var clip = makeClip(name)
    clip.analysisStatus = .complete
    clip.sections = sections
    return clip
  }

  func testOneBadMomentDoesNotSinkAGoodClipAndBestPartSkipsIt() throws {
    let clip = analyzed("A.MP4", [
      section(0, sharp: 10, steady: 5), section(1), section(2), section(3), section(4), section(5, steady: 10),
    ])
    let suggestion = try XCTUnwrap(clip.suggestion())
    XCTAssertGreaterThanOrEqual(suggestion.stars, 4)
    XCTAssertEqual(suggestion.bestPart, 10...50)
    XCTAssertEqual(suggestion.bestPartText, "Best part: 0:10 to 0:50")
  }

  func testPrioritiesChangeTheSuggestion() throws {
    let clip = analyzed("A.MP4", [section(0, steady: 5), section(1, steady: 5)])
    let all = try XCTUnwrap(clip.suggestion())
    XCTAssertTrue(all.concerns.contains("shaky camera"))
    var priorities = RatingPriorities()
    priorities.steady = false
    let without = try XCTUnwrap(clip.suggestion(priorities: priorities))
    XCTAssertGreaterThan(without.stars, all.stars)
    XCTAssertFalse(without.concerns.contains("shaky camera"))
  }

  func testShootThatIsDarkOnPurposeIsNotMarkedDown() throws {
    let clips = (0..<5).map { analyzed("D\($0).MP4", [section(0, brightness: 0.12)]) }
    let project = ClipVaultProject(name: "Concert", projectFolderPath: "/tmp", clips: clips)
    let alone = try XCTUnwrap(clips[0].suggestion())
    let together = try XCTUnwrap(project.suggestions()[clips[0].id])
    XCTAssertTrue(alone.concerns.contains("too dark"))
    XCTAssertFalse(together.concerns.contains("too dark"))
  }

  func testSectionsAndPrioritiesSurviveSaving() throws {
    var project = ClipVaultProject(
      name: "Test", projectFolderPath: "/tmp", clips: [analyzed("A.MP4", [section(0), section(1)])])
    project.ratingPriorities = RatingPriorities(sharp: true, steady: false, light: true, faces: false)
    let decoded = try JSONDecoder().decode(ClipVaultProject.self, from: JSONEncoder().encode(project))
    XCTAssertEqual(decoded.clips[0].sections, project.clips[0].sections)
    XCTAssertEqual(decoded.ratingPriorities, project.ratingPriorities)
  }

  // MARK: - Outside assistants

  func testAssistantAnswerIsParsedStrictly() {
    let clips = ["C0001.MP4", "C0002.MP4", "C0003.MP4"].map(makeClip)
    let answer = """
      Here are my suggestions:
      | C0001.MP4 | 4 | Sermon, Speaker | Clear and steady |
      - C0002.MP4 | | Music
      C0003.MP4 | 9 |
      C0009.MP4 | 5 | Unknown clip
      C0001.MP4 | 1 | Second answer for the same clip
      """
    let result = AssistantSuggestion.parse(answer, clips: clips)
    XCTAssertEqual(result.map(\.clipName), ["C0001.MP4", "C0002.MP4"])
    XCTAssertEqual(result[0].stars, 4)
    XCTAssertEqual(result[0].tags, ["Sermon", "Speaker"])
    XCTAssertEqual(result[0].reason, "Clear and steady")
    XCTAssertNil(result[1].stars)
    XCTAssertEqual(result[1].tags, ["Music"])
  }

  func testAssistantFolderSharesNoPathsAndNeverTakesOverAnotherFolder() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("assistant-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let existing = root.appendingPathComponent("Worship", isDirectory: true)
    try fm.createDirectory(at: existing, withIntermediateDirectories: true)
    try Data("mine".utf8).write(to: existing.appendingPathComponent("clips.json"))
    let still = root.appendingPathComponent("thumb.jpg")
    try Data([1, 2, 3]).write(to: still)
    var clip = analyzed("C0001.MP4", [section(0)])
    clip.copyStatus = .copied
    let project = ClipVaultProject(name: "Worship", projectFolderPath: "/secret/place", clips: [clip])
    let service = AssistantFolderService()

    let first = try service.write(project: project, to: root, includeStills: true, stillURL: { _ in still })
    XCTAssertEqual(first.lastPathComponent, "Worship_1")
    XCTAssertEqual(try String(contentsOf: existing.appendingPathComponent("clips.json"), encoding: .utf8), "mine")
    let text = try String(contentsOf: first.appendingPathComponent("clips.json"), encoding: .utf8)
    XCTAssertTrue(text.contains("C0001.MP4"))
    XCTAssertFalse(text.contains("secret"))
    XCTAssertFalse(text.contains("Volumes"))
    XCTAssertTrue(fm.fileExists(atPath: first.appendingPathComponent("Stills/C0001.MP4.jpg").path))

    let second = try service.write(project: project, to: root, includeStills: false, stillURL: { _ in still })
    XCTAssertEqual(second, first, "The same project updates its own folder")
    XCTAssertFalse(
      fm.fileExists(atPath: first.appendingPathComponent("Stills").path), "Turning stills off removes them")
  }

  // MARK: - Library

  @MainActor
  func testDecidingMovesToTheNextUnratedClipAndSearchFindsNotes() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("review-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var clips = ["A.MP4", "B.MP4", "C.MP4"].map(makeClip)
    clips[1].applyRating(3)
    clips[2].customNotes = "Children's story"
    let vm = LibraryViewModel(project: ClipVaultProject(name: "T", projectFolderPath: folder.path, clips: clips))
    vm.sortOption = .filename
    vm.select(clips[0])

    vm.decide(.keep)
    XCTAssertEqual(vm.project.clips[0].cullStatus, .keep)
    XCTAssertEqual(vm.selectedClipID, clips[2].id, "The clip that is already rated is skipped")

    vm.searchText = "story children"
    XCTAssertEqual(vm.filteredClips.map(\.currentFilename), ["C.MP4"])
    vm.searchText = "nothing like this"
    XCTAssertTrue(vm.filteredClips.isEmpty)
  }
}
