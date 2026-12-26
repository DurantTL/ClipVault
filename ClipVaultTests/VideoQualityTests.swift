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

  /// Where the camera points, in thousandths of the picture width, and its tilt.
  private struct Camera {
    var x = 0.0
    var y = 0.0
    var tilt = 0.0
  }

  /// Scores three seconds of a made-up scene. `person` is the center and size of
  /// someone in front of the background, in picture widths.
  private func motion(
    gain: (Double) -> Double = { _ in 1 }, person: ((Double) -> (x: Double, size: Double))? = nil,
    camera: (Double) -> Camera
  ) -> CameraMotion.Result? {
    let w = 320
    let h = 180
    let rate = 24.0
    let frames = (0..<Int(rate * 3)).map { index -> CameraMotion.Frame in
      let time = Double(index) / rate
      let view = camera(time)
      let light = gain(time)
      let someone = person?(time)
      let co = cos(view.tilt)
      let si = sin(view.tilt)
      var pixels = [UInt8](repeating: 0, count: w * h)
      Self.scene.withUnsafeBufferPointer { scene in
        for row in 0..<h {
          for column in 0..<w {
            let px = Double(column - w / 2)
            let py = Double(row - h / 2)
            var x = co * px - si * py + view.x * 0.32
            var y = si * px + co * py + view.y * 0.32
            if let someone {
              let dx = x / Double(w) - someone.x
              let dy = y / Double(w)
              if dx * dx + dy * dy < someone.size * someone.size {
                x = dx * Double(w) + 97
                y += 131
              }
            }
            let left = x.rounded(.down)
            let top = y.rounded(.down)
            let u = x - left
            let v = y - top
            let a = Int(left) & 511
            let b = Int(top) & 511
            let upper = scene[b * 512 + a] * (1 - u) + scene[b * 512 + (a + 1) & 511] * u
            let next = ((b + 1) & 511) * 512
            let lower = scene[next + a] * (1 - u) + scene[next + (a + 1) & 511] * u
            pixels[row * w + column] = UInt8(min(255, max(0, (upper * (1 - v) + lower * v) * light)))
          }
        }
      }
      return pixels.withUnsafeBufferPointer {
        CameraMotion.Frame(LumaPlane(base: $0.baseAddress!, width: w, height: h, bytesPerRow: w))
      }
    }
    let steps = zip(frames, frames.dropFirst()).map { CameraMotion.step(from: $0, to: $1) }
    return CameraMotion.result(of: steps, interval: 1 / rate)
  }

  /// Large and small smooth detail, the same every time.
  private static let scene: [Double] = {
    var state: UInt64 = 88_172_645_463_325_252
    func random() -> Double {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return Double(state % 1000) / 1000 - 0.5
    }
    var result = [Double](repeating: 120, count: 512 * 512)
    for (cell, strength) in [(64, 120.0), (16, 90.0), (6, 60.0)] {
      let n = 512 / cell + 2
      let grid = (0..<(n * n)).map { _ in random() }
      for y in 0..<512 {
        for x in 0..<512 {
          let gx = x / cell
          let gy = y / cell
          let u = Double(x % cell) / Double(cell)
          let v = Double(y % cell) / Double(cell)
          let upper = grid[gy * n + gx] * (1 - u) + grid[gy * n + gx + 1] * u
          let lower = grid[(gy + 1) * n + gx] * (1 - u) + grid[(gy + 1) * n + gx + 1] * u
          result[y * 512 + x] += (upper * (1 - v) + lower * v) * strength
        }
      }
    }
    return result
  }()

  private func sway(_ size: Double) -> (Double) -> Camera {
    { Camera(x: size * sin($0 * 6.28), y: size * 0.8 * sin($0 * 7.5 + 2)) }
  }

  func testStandAndSmoothPanAreSteady() throws {
    let still = try XCTUnwrap(motion { _ in Camera() })
    XCTAssertGreaterThan(still.steadiness, 95)
    XCTAssertLessThan(still.movement, 5)
    let pan = try XCTUnwrap(motion { time in
      let part = min(1, max(0, (time - 0.4) / 2.2))
      return Camera(x: 400 * part * part * (3 - 2 * part))
    })
    XCTAssertGreaterThan(pan.steadiness, 80, "Starting and stopping a pan is not shake")
    XCTAssertGreaterThan(pan.movement, 10)
  }

  func testPeopleAndFlashingLightAreNotCameraShake() throws {
    let walker = try XCTUnwrap(motion(person: { (x: $0 * 0.4 - 0.6, size: 0.18) }) { _ in Camera() })
    XCTAssertGreaterThan(walker.steadiness, 90)
    let close = try XCTUnwrap(motion(person: { (x: 0.03 * sin($0 * 6), size: 0.3) }) { _ in Camera() })
    XCTAssertGreaterThan(close.steadiness, 90)
    let flashing = try XCTUnwrap(motion(gain: { Int($0 * 10) % 2 == 0 ? 1 : 0.5 }) { _ in Camera() })
    XCTAssertGreaterThan(flashing.steadiness, 90)
  }

  func testSlowSwayAndTiltAreFoundEvenWithSomeoneInFront() throws {
    let slight = try XCTUnwrap(motion(camera: sway(2))).steadiness
    let clear = try XCTUnwrap(motion(camera: sway(10))).steadiness
    XCTAssertLessThan(clear, 35)
    XCTAssertGreaterThan(slight, clear + 25)
    let withPerson = try XCTUnwrap(motion(person: { (x: $0 * 0.4 - 0.6, size: 0.18) }, camera: sway(10)))
    XCTAssertLessThan(withPerson.steadiness, 35)
    let tilt = try XCTUnwrap(motion { Camera(tilt: 0.0175 * sin($0 * 9.4)) })
    XCTAssertLessThan(tilt.steadiness, 40)
  }

  func testQuickShakeAndASingleBumpAreFound() throws {
    let shake = try XCTUnwrap(motion { Camera(x: Int(($0 * 24).rounded()) % 2 == 0 ? 0 : 6) })
    XCTAssertLessThan(shake.steadiness, 20)
    let bump = try XCTUnwrap(motion { Camera(y: $0 > 1.4 && $0 < 1.7 ? 25 * sin(($0 - 1.4) * 20.9) : 0) })
    XCTAssertLessThan(bump.steadiness, 60)
  }

  func testBlankPictureIsNotJudged() {
    let blank = measure([UInt8](repeating: 120, count: width * height)) { CameraMotion.Frame($0) }
    XCTAssertNil(CameraMotion.step(from: blank, to: blank))
    XCTAssertNil(CameraMotion.result(of: [CameraMotion.Step?](repeating: nil, count: 20), interval: 1.0 / 30))
  }

  func testShakyPartsAreNamed() throws {
    let steady = section(0)
    var clip = analyzed("A.MP4", [steady, section(1, steady: 10), section(2, steady: 20), section(3), section(4)])
    XCTAssertEqual(clip.shakyParts, [10...30])
    let camera = try XCTUnwrap(clip.suggestion()?.findings.first { $0.title == "Camera" })
    XCTAssertEqual(camera.detail, "Shaky: 0:10 to 0:30")
    XCTAssertEqual(camera.text, "Shaky in places", "A steady half does not hide the rest")
    XCTAssertEqual(camera.goodDetail, "Steadiest: 0:00 to 0:10, 0:30 to 0:50")
    clip.sections = [section(0, steady: 5), section(1, steady: 5)]
    XCTAssertEqual(clip.shakyParts, [], "Nothing to point at when all of it shakes")
    XCTAssertEqual(clip.suggestion()?.findings.first { $0.title == "Camera" }?.detail,
      "Shaky all the way through, worst: 0:00 to 0:10")
  }

  func testLeastShakyPartsAreNamedInAShakyClip() throws {
    func camera(_ steadiness: [Double]) throws -> ClipFinding {
      let clip = analyzed("A.MP4", steadiness.enumerated().map { section($0.offset, steady: $0.element) })
      return try XCTUnwrap(clip.suggestion()?.findings.first { $0.title == "Camera" })
    }
    let shaky = try camera([5, 30, 28, 4])
    XCTAssertEqual(shaky.detail, "Shaky all the way through, worst: 0:30 to 0:40")
    XCTAssertEqual(shaky.goodDetail, "Least shaky: 0:10 to 0:30")
    let mixed = try camera([40, 30, 45, 10])
    XCTAssertEqual(mixed.detail, "Shaky: 0:10 to 0:20, 0:30 to 0:40")
    XCTAssertEqual(mixed.goodDetail, "Least shaky: 0:00 to 0:10, 0:20 to 0:30", "No part is in both lists")
    XCTAssertEqual(try camera([80, 95, 75]).goodDetail, "Steady all the way through")
    let even = try camera([38, 42, 36])
    XCTAssertEqual(even.detail, "Most movement: 0:20 to 0:30", "Times are given even when all parts are alike")
    XCTAssertEqual(even.goodDetail, "Least shaky: 0:10 to 0:20")
    XCTAssertEqual(
      try camera([90, 90, 5, 90, 5, 90, 90, 5, 90]).goodDetail,
      "Steadiest: 0:00 to 0:20, 0:30 to 0:40, 0:50 to 1:10 and 1 more")
  }

  func testOldShakeResultsAreNotShownOrUsed() throws {
    var clip = analyzed("A.MP4", [section(0, steady: 95), section(1, steady: 5)])
    clip.analysisVersion = 2
    XCTAssertNil(clip.steadinessScore)
    let suggestion = try XCTUnwrap(clip.suggestion())
    let camera = try XCTUnwrap(suggestion.findings.first { $0.title == "Camera" })
    XCTAssertEqual(camera.text, "Check again")
    XCTAssertNil(camera.detail)
    XCTAssertFalse(suggestion.strengths.contains("steady camera"))
  }

  @MainActor
  func testCheckAllClipsCoversTheWholeProjectAndReportsMissingFiles() async throws {
    let project = ClipVaultProject(
      name: "Test", projectFolderPath: "/tmp/none-\(UUID().uuidString)",
      clips: ["A.MP4", "B.MP4", "C.MP4"].map { analyzed($0, [section(0)]) })
    let vm = LibraryViewModel(project: project)
    vm.selectedClipID = project.clips[0].id
    vm.selectedClipIDs = [project.clips[0].id]
    vm.analyzeAllClips()
    for _ in 0..<200 where vm.isAnalyzing { try await Task.sleep(nanoseconds: 20_000_000) }
    XCTAssertFalse(vm.isAnalyzing)
    XCTAssertNil(vm.analysisProgress)
    XCTAssertTrue(vm.operationError?.hasPrefix("3 clips could not be checked") == true, vm.operationError ?? "no message")
  }

  func testLongClipsAreCheckedInMorePlaces() {
    XCTAssertEqual(VideoQualityService.sectionCount(mode: .balanced, duration: 60), 20)
    XCTAssertEqual(VideoQualityService.sectionCount(mode: .balanced, duration: 3600), 40)
    XCTAssertEqual(VideoQualityService.sectionCount(mode: .fast, duration: 3600), 20)
    XCTAssertEqual(VideoQualityService.sectionCount(mode: .fast, duration: 3), 1)
    XCTAssertEqual(VideoQualityService.sectionCount(mode: .fast, duration: 19), 9, "Every two seconds in a short clip")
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
    clip.analysisVersion = Clip.currentAnalysisVersion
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
