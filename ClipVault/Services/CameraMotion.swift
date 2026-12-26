import Foundation

/// One 8-bit brightness plane of a video frame.
struct LumaPlane {
  let base: UnsafePointer<UInt8>
  let width: Int
  let height: Int
  let bytesPerRow: Int
}

/// Follows the camera, not the people in front of it.
///
/// Each pair of frames is compared in about 40 small tiles. The tiles that agree
/// on one movement, including tilt, are taken as the background; a person walking
/// through disagrees and is left out. Free of AVFoundation so it can be tested on
/// pictures with known movement.
enum CameraMotion {
  /// A small copy of a frame, at two sizes.
  struct Frame {
    fileprivate let full: Gray
    fileprivate let half: Gray

    init(_ plane: LumaPlane) {
      full = Gray(plane)
      half = full.halved()
    }
  }

  /// Camera movement between two frames, in thousandths of the picture width.
  struct Step: Equatable {
    var x: Double
    var y: Double
    /// Tilt, as the distance it moves a point well away from the center.
    var roll: Double
  }

  struct Result: Equatable {
    /// 0–100. The worse of quick shake and slower sway.
    var steadiness: Double
    /// 0–100. A smooth pan is high here and still steady.
    var movement: Double
  }

  // MARK: - Movement between two frames

  private struct Tile {
    var x: Double
    var y: Double
    var dx: Double
    var dy: Double
    var weight: Double
  }

  private struct Model {
    var x = 0.0
    var y = 0.0
    var turn = 0.0
    var zoom = 0.0

    func error(_ tile: Tile) -> Double {
      hypot(x + zoom * tile.x - turn * tile.y - tile.dx, y + turn * tile.x + zoom * tile.y - tile.dy)
    }
  }

  /// Nil when the picture has too little detail, or nothing in it agrees.
  static func step(from first: Frame, to second: Frame) -> Step? {
    let a = first.full
    let b = second.full
    guard a.width == b.width, a.height == b.height, a.width >= 96, a.height >= 64 else { return nil }
    let guess = (
      x: shift(from: a.columnMeans, to: b.columnMeans) ?? 0, y: shift(from: a.rowMeans, to: b.rowMeans) ?? 0
    )
    let size = 32
    let columns = max(3, a.width / 40)
    let rows = max(2, a.height / 36)
    var tiles: [Tile] = []
    for row in 0..<rows {
      for column in 0..<columns {
        let left = 2 + (a.width - size - 4) * column / (columns - 1)
        let top = 2 + (a.height - size - 4) * row / (rows - 1)
        guard let start = first.half.follow(
          into: second.half, left: left / 2, top: top / 2, size: size / 2,
          starts: [(guess.x / 2, guess.y / 2), (0, 0)], minimumMatch: 0.5),
          let found = a.follow(
            into: b, left: left, top: top, size: size, starts: [(start.x * 2, start.y * 2)], minimumMatch: 0.8)
        else { continue }
        // The subject is usually in the middle, so the outside counts for more.
        let x = Double(left + size / 2) - Double(a.width) / 2
        let y = Double(top + size / 2) - Double(a.height) / 2
        let outside = max(abs(x) / Double(a.width), abs(y) / Double(a.height)) > 0.28
        tiles.append(Tile(x: x, y: y, dx: found.x, dy: found.y, weight: outside ? 1.5 : 1))
      }
    }
    guard tiles.count >= 4, let model = agreement(tiles) else { return nil }
    let unit = 1000 / Double(a.width)
    return Step(x: model.x * unit, y: model.y * unit, roll: model.turn * 350)
  }

  private static func agreement(_ tiles: [Tile]) -> Model? {
    func support(_ model: Model, within limit: Double) -> Double {
      tiles.reduce(0) { $0 + (model.error($1) < limit ? $1.weight : 0) }
    }
    func limit(_ model: Model) -> Double { 0.35 + 0.08 * hypot(model.x, model.y) }

    var best = Model()
    var bestSupport = 0.0
    for i in tiles.indices {
      for j in tiles.indices where j > i {
        let px = tiles[j].x - tiles[i].x
        let py = tiles[j].y - tiles[i].y
        let length = px * px + py * py
        guard length > 3000 else { continue }
        let qx = tiles[j].dx - tiles[i].dx
        let qy = tiles[j].dy - tiles[i].dy
        var model = Model()
        model.zoom = (qx * px + qy * py) / length
        model.turn = (qy * px - qx * py) / length
        guard abs(model.zoom) < 0.08, abs(model.turn) < 0.08 else { continue }
        model.x = tiles[i].dx - model.zoom * tiles[i].x + model.turn * tiles[i].y
        model.y = tiles[i].dy - model.turn * tiles[i].x - model.zoom * tiles[i].y
        let value = support(model, within: limit(model))
        if value > bestSupport {
          bestSupport = value
          best = model
        }
      }
    }
    // A moving camera moves everything. When part of the picture stands perfectly
    // still, the camera did too, even if a person fills most of the frame.
    let total = tiles.reduce(0) { $0 + $1.weight }
    let still = support(Model(), within: 0.12)
    let clearlyMoved = hypot(best.x, best.y) + abs(best.turn) * 160 > 0.5
    if clearlyMoved, still >= max(5, total * 0.12) { return Model() }
    guard bestSupport >= total * 0.3 else { return nil }

    for _ in 0..<2 {
      let used = tiles.filter { best.error($0) < limit(best) }
      guard used.count >= 3 else { return nil }
      let weight = used.reduce(0) { $0 + $1.weight }
      let cx = used.reduce(0) { $0 + $1.x * $1.weight } / weight
      let cy = used.reduce(0) { $0 + $1.y * $1.weight } / weight
      let mx = used.reduce(0) { $0 + $1.dx * $1.weight } / weight
      let my = used.reduce(0) { $0 + $1.dy * $1.weight } / weight
      // The added amount keeps a few tiles close together from inventing tilt.
      var spread = 8000.0
      var zoom = 0.0
      var turn = 0.0
      for tile in used {
        let px = tile.x - cx
        let py = tile.y - cy
        spread += (px * px + py * py) * tile.weight
        zoom += ((tile.dx - mx) * px + (tile.dy - my) * py) * tile.weight
        turn += ((tile.dy - my) * px - (tile.dx - mx) * py) * tile.weight
      }
      best.zoom = zoom / spread
      best.turn = turn / spread
      best.x = mx - best.zoom * cx + best.turn * cy
      best.y = my - best.turn * cx - best.zoom * cy
    }
    return best
  }

  /// Distance between two brightness profiles. Only a starting point for the
  /// tiles, so that fast pans are found.
  private static func shift(from first: [Double], to second: [Double]) -> Double? {
    let count = min(first.count, second.count) - 1
    guard count > 40 else { return nil }
    let a = (0..<count).map { first[$0 + 1] - first[$0] }
    let b = (0..<count).map { second[$0 + 1] - second[$0] }
    let reach = min(count / 4, 32)
    var best: (offset: Int, error: Double)?
    for offset in -reach...reach {
      var sum = 0.0
      let range = max(0, -offset)..<min(count, count - offset)
      for index in range {
        let difference = a[index] - b[index + offset]
        sum += difference * difference
      }
      let error = sum / Double(range.count)
      if best == nil || error < best!.error { best = (offset, error) }
    }
    return best.map { Double($0.offset) }
  }

  // MARK: - From movement to a score

  /// `steps` holds nil where a pair of frames could not be compared.
  static func result(of steps: [Step?], interval: Double) -> Result? {
    let known = steps.indices.filter { steps[$0] != nil }
    guard steps.count >= 4, interval > 0, Double(known.count) >= Double(steps.count) * 0.7 else { return nil }
    let filled = steps.indices.map { index in
      steps[index] ?? steps[known.min { abs($0 - index) < abs($1 - index) }!]!
    }
    let axes = [filled.map(\.x), filled.map(\.y), filled.map(\.roll)]
    let shake = quickShake(axes, interval: interval)
    let sway = slowSway(axes, interval: interval)
    let speed = filled.map { hypot($0.x, $0.y) }.reduce(0, +) / Double(filled.count)
    var steadiness = min(100, max(0, 100 - (shake - 0.6) / 3.4 * 100))
    if let sway {
      // Even steps on a logarithmic scale: 14 is a good stand, 300 is a stumble.
      steadiness = min(steadiness, min(100, max(0, 100 - log(max(sway, 1) / 14) / log(300.0 / 14) * 100)))
    }
    return Result(steadiness: steadiness, movement: min(100, speed * ((1.0 / 30) / interval) * 6))
  }

  /// Changes in speed from one frame to the next, at 30 frames per second. The
  /// worse half counts, so a bump is not averaged away by the calm around it.
  private static func quickShake(_ axes: [[Double]], interval: Double) -> Double {
    let count = axes[0].count - 1
    let changes = (0..<count).map { index in
      axes.reduce(0) { $0 + pow($1[index + 1] - $1[index], 2) }
    }
    let size = max(3, Int((0.5 / interval).rounded()))
    let blocks = stride(from: 0, to: count, by: size).compactMap { start -> Double? in
      let block = changes[start..<min(count, start + size)]
      return block.count >= min(3, count) ? block.reduce(0, +) / Double(block.count) : nil
    }.sorted(by: >)
    let worst = blocks.prefix((blocks.count + 1) / 2)
    let average = worst.reduce(0, +) / Double(max(1, worst.count))
    return average.squareRoot() * pow((1.0 / 30) / interval, 2)
  }

  /// Back-and-forth movement too slow to be a jolt. Speeding up into a pan and
  /// slowing down out of it is one rise and one fall, which is left out.
  private static func slowSway(_ axes: [[Double]], interval: Double) -> Double? {
    let length = Double(axes[0].count) * interval
    guard length >= 1.5 else { return nil }
    let reach = max(1, Int((0.25 / interval).rounded()))
    let kernel = (-reach...reach).map { exp(-0.5 * pow(Double($0) * interval / 0.1, 2)) }
    let total = axes.reduce(0.0) { sum, axis in
      let speed = axis.indices.map { index -> Double in
        var value = 0.0
        var weight = 0.0
        for offset in -reach...reach where axis.indices.contains(index + offset) {
          value += axis[index + offset] * kernel[offset + reach]
          weight += kernel[offset + reach]
        }
        return value / weight / interval
      }
      let travel = zip(speed, speed.dropFirst()).reduce(0) { $0 + abs($1.1 - $1.0) }
      let range = (speed.max() ?? 0) - (speed.min() ?? 0)
      return sum + pow(max(0, travel - 2 * range) / length, 2)
    }
    return total.squareRoot()
  }
}

/// A small gray picture.
private struct Gray {
  let width: Int
  let height: Int
  var values: [Float]

  init(_ plane: LumaPlane) {
    let bin = max(1, Int((Double(plane.width) / 320).rounded()))
    width = plane.width / bin
    height = plane.height / bin
    values = [Float](repeating: 0, count: width * height)
    let step = max(1, bin / 4)
    let samples = Float(((bin + step - 1) / step) * ((bin + step - 1) / step))
    for y in 0..<height {
      for x in 0..<width {
        var sum = 0
        for row in stride(from: y * bin, to: (y + 1) * bin, by: step) {
          let line = plane.base + row * plane.bytesPerRow + x * bin
          for column in stride(from: 0, to: bin, by: step) { sum += Int(line[column]) }
        }
        values[y * width + x] = Float(sum) / samples
      }
    }
  }

  private init(width: Int, height: Int, values: [Float]) {
    self.width = width
    self.height = height
    self.values = values
  }

  func halved() -> Gray {
    let w = width / 2
    let h = height / 2
    var result = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
      for x in 0..<w {
        let at = 2 * y * width + 2 * x
        result[y * w + x] = (values[at] + values[at + 1] + values[at + width] + values[at + width + 1]) / 4
      }
    }
    return Gray(width: w, height: h, values: result)
  }

  var columnMeans: [Double] {
    var sums = [Double](repeating: 0, count: width)
    for y in 0..<height { for x in 0..<width { sums[x] += Double(values[y * width + x]) } }
    return sums.map { $0 / Double(height) }
  }

  var rowMeans: [Double] {
    (0..<height).map { y in Double(values[(y * width)..<((y + 1) * width)].reduce(0, +)) / Double(width) }
  }

  /// Finds where one tile went in the next frame, to a small part of a pixel.
  /// Compares shapes, not brightness, so flashing light is not movement.
  func follow(
    into next: Gray, left: Int, top: Int, size: Int, starts: [(x: Double, y: Double)], minimumMatch: Float
  ) -> (x: Double, y: Double)? {
    values.withUnsafeBufferPointer { a in
      next.values.withUnsafeBufferPointer { b in
        let count = Float(size * size)
        var mean: Float = 0
        var energy: Float = 0
        var xx: Float = 0
        var xy: Float = 0
        var yy: Float = 0
        for y in top..<(top + size) {
          for x in left..<(left + size) {
            let at = y * width + x
            let gx = (a[at + 1] - a[at - 1]) / 2
            let gy = (a[at + width] - a[at - width]) / 2
            mean += a[at]
            energy += a[at] * a[at]
            xx += gx * gx
            xy += gx * gy
            yy += gy * gy
          }
        }
        mean /= count
        let spread = (max(0, energy / count - mean * mean)).squareRoot()
        // Needs detail in both directions; along a plain edge the answer is a guess.
        let half = (xx + yy) / 2
        let least = half - ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
        guard spread > 1.5, least / count > 0.4 else { return nil }
        let determinant = xx * yy - xy * xy

        /// Match from -1 to 1 at an offset, and the correction it suggests.
        func compare(_ dx: Float, _ dy: Float) -> (match: Float, x: Float, y: Float)? {
          let fx = dx.rounded(.down)
          let fy = dy.rounded(.down)
          let x0 = left + Int(fx)
          let y0 = top + Int(fy)
          guard x0 >= 0, y0 >= 0, x0 + size + 1 <= next.width, y0 + size + 1 <= next.height else { return nil }
          let u = dx - fx
          let v = dy - fy
          let w00 = (1 - u) * (1 - v)
          let w10 = u * (1 - v)
          let w01 = (1 - u) * v
          let w11 = u * v
          func sample(_ x: Int, _ y: Int) -> Float {
            let at = (y0 + y) * next.width + x0 + x
            // The last row and column only have a neighbor when they need one.
            return b[at] * w00 + (u > 0 ? b[at + 1] * w10 : 0) + (v > 0 ? b[at + next.width] * w01 : 0)
              + (u > 0 && v > 0 ? b[at + next.width + 1] * w11 : 0)
          }
          var sum: Float = 0
          var squares: Float = 0
          var product: Float = 0
          for y in 0..<size {
            for x in 0..<size {
              let value = sample(x, y)
              sum += value
              squares += value * value
              product += value * a[(top + y) * width + left + x]
            }
          }
          let other = sum / count
          let otherSpread = (max(0, squares / count - other * other)).squareRoot()
          guard otherSpread > 0.5 else { return nil }
          let gain = spread / otherSpread
          var ex: Float = 0
          var ey: Float = 0
          for y in 0..<size {
            for x in 0..<size {
              let at = (top + y) * width + left + x
              let difference = (a[at] - mean) - (sample(x, y) - other) * gain
              ex += difference * (a[at + 1] - a[at - 1]) / 2
              ey += difference * (a[at + width] - a[at - width]) / 2
            }
          }
          return (
            (product / count - mean * other) / (spread * otherSpread),
            (yy * ex - xy * ey) / determinant, (xx * ey - xy * ex) / determinant
          )
        }

        var best: (match: Float, x: Float, y: Float)?
        var dx: Float = 0
        var dy: Float = 0
        for start in starts {
          if let value = compare(Float(start.x), Float(start.y)), best == nil || value.match > best!.match {
            best = value
            dx = Float(start.x)
            dy = Float(start.y)
          }
        }
        guard var current = best else { return nil }
        for _ in 0..<8 {
          let moveX = min(2, max(-2, current.x))
          let moveY = min(2, max(-2, current.y))
          guard let value = compare(dx + moveX, dy + moveY) else { return nil }
          if value.match < current.match - 0.02 { break }
          dx += moveX
          dy += moveY
          current = value
          if abs(moveX) + abs(moveY) < 0.01 { break }
        }
        return current.match >= minimumMatch ? (Double(dx), Double(dy)) : nil
      }
    }
  }
}
