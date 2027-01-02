import Foundation
import InkCore

/// The lines of a graph, in page units: the functions sampled, and the axes with their ticks.
struct GraphGeometry: Equatable {
  var curves: [[Vec2]]
  var axes: [[Vec2]]
}

/// Plots functions of x into a frame of the page. A curve is cut where the function has no value (1/0, sqrt of a negative) and where it jumps
/// across the whole height between neighbouring samples with the sign changed (the asymptotes of tan x and 1/x: no vertical join), and
/// everything is clipped to the frame.
enum GraphPlotter {
  static let maximumSamples = 1500
  static let tickLength = 3.0

  static func plot(_ spec: GraphSpec, expressions: [MathExpression]) -> GraphGeometry {
    let frame = spec.frame
    let xs = spec.xRange, ys = spec.yRange
    let xSpan = xs.upperBound - xs.lowerBound, ySpan = ys.upperBound - ys.lowerBound
    func screenX(_ x: Double) -> Double { frame.minX + (x - xs.lowerBound) / xSpan * frame.width }
    func screenY(_ y: Double) -> Double { frame.maxY - (y - ys.lowerBound) / ySpan * frame.height }

    let samples = min(max(Int(frame.width / 0.6), 120), maximumSamples)
    var curves: [[Vec2]] = []
    for expression in expressions {
      var piece: [Vec2] = []
      var previous: Double?
      func close() {
        if piece.count > 1 { curves.append(contentsOf: PathClipper.clip(InkPath(piece.map { PathPoint($0, r: 0) }), to: frame).map { $0.points.map(\.p) }) }
        piece = []
      }
      for i in 0..<samples {
        let x = xs.lowerBound + xSpan * Double(i) / Double(samples - 1)
        let y = expression.value(at: x)
        guard y.isFinite else {
          close()
          previous = nil
          continue
        }
        if let p = previous, (p < 0) != (y < 0), abs(y - p) > ySpan { close() }
        previous = y
        let sy = min(max(screenY(y), -1e7), 1e7)
        piece.append(Vec2(screenX(x), sy))
      }
      close()
    }
    return GraphGeometry(curves: curves, axes: spec.axes ? axes(spec, screenX: screenX, screenY: screenY) : [])
  }

  private static func axes(_ spec: GraphSpec, screenX: (Double) -> Double, screenY: (Double) -> Double) -> [[Vec2]] {
    let frame = spec.frame
    let xs = spec.xRange, ys = spec.yRange
    let axisY = screenY(min(max(0, ys.lowerBound), ys.upperBound))
    let axisX = screenX(min(max(0, xs.lowerBound), xs.upperBound))
    var out: [[Vec2]] = [
      [Vec2(frame.minX, axisY), Vec2(frame.maxX, axisY)],
      [Vec2(axisX, frame.minY), Vec2(axisX, frame.maxY)],
    ]
    for value in ticks(in: xs) where abs(value) > 1e-9 * max(abs(xs.lowerBound), abs(xs.upperBound)) {
      let x = screenX(value)
      out.append([Vec2(x, axisY - tickLength), Vec2(x, axisY + tickLength)])
    }
    for value in ticks(in: ys) where abs(value) > 1e-9 * max(abs(ys.lowerBound), abs(ys.upperBound)) {
      let y = screenY(value)
      out.append([Vec2(axisX - tickLength, y), Vec2(axisX + tickLength, y)])
    }
    return out
  }

  /// Tick values at a round step (1, 2 or 5 times a power of ten) giving about six ticks.
  static func ticks(in range: ClosedRange<Double>) -> [Double] {
    let span = range.upperBound - range.lowerBound
    guard span > 0, span.isFinite else { return [] }
    let raw = span / 6
    let magnitude = pow(10, floor(log10(raw)))
    let step = [1.0, 2, 5, 10].map { $0 * magnitude }.first { $0 >= raw } ?? 10 * magnitude
    let first = Int((range.lowerBound / step).rounded(.up)), last = Int((range.upperBound / step).rounded(.down))
    guard last >= first, last - first <= 60 else { return [] }
    return (first...last).map { Double($0) * step }
  }
}
