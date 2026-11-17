import CoreGraphics
import Foundation

/// Scribble-to-erase by simple rules (decision D3: no ML model). GoodNotes'
/// non-iOS apps use an LSTM after a point-count threshold (ONNX Runtime blog,
/// 2024-11-18); this is the cheap first try the plan calls for. A stroke is a
/// scribble when it
///  - has at least `minPoints` samples,
///  - goes back and forth along its own main axis at least `minReversals`
///    times (a reversal = moving back by more than `reversalFraction` of the
///    extent, so the humps of cursive "mmm", which only oscillate ACROSS the
///    writing direction, never count),
///  - is long for its box (path length ≥ `minLengthToDiagonal` × the box
///    diagonal), and quick (≥ `minSpeed` points a second),
/// AND lies over ink: it erases only strokes that sit mostly inside its box
/// (`coverage` of their points). A scribble over nothing stays as ink.
/// Pure geometry on display (≈ screen) points; unit-tested in `ScribbleDetectorTests`.
enum ScribbleDetector {
  static let minPoints = 16
  static let minReversals = 3
  static let reversalFraction: CGFloat = 0.25
  static let minLengthToDiagonal: CGFloat = 2.5
  static let minSpeed: CGFloat = 200
  static let coverage: CGFloat = 0.6
  /// Slack round the scribble's box when testing what it covers.
  static let boxSlack: CGFloat = 6

  static func pathLength(_ points: [CGPoint]) -> CGFloat {
    zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
  }

  static func bounds(_ points: [CGPoint]) -> CGRect {
    guard let first = points.first else { return .null }
    var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
    for p in points { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  /// Back-and-forth turns along the stroke's principal axis.
  static func reversals(_ points: [CGPoint]) -> Int {
    guard points.count >= 3 else { return 0 }
    let n = CGFloat(points.count)
    let mx = points.reduce(0) { $0 + $1.x } / n, my = points.reduce(0) { $0 + $1.y } / n
    var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
    for p in points { let dx = p.x - mx, dy = p.y - my; sxx += dx * dx; syy += dy * dy; sxy += dx * dy }
    let angle = 0.5 * atan2(2 * sxy, sxx - syy)
    let axis = CGPoint(x: cos(angle), y: sin(angle))
    let projected = points.map { ($0.x - mx) * axis.x + ($0.y - my) * axis.y }
    guard let lo = projected.min(), let hi = projected.max(), hi - lo > 4 else { return 0 }
    let threshold = max(4, (hi - lo) * reversalFraction)
    var count = 0
    var direction = 0 // +1 rising, -1 falling, 0 not yet moved past the threshold
    var extreme = projected[0]
    for v in projected.dropFirst() {
      switch direction {
      case 0:
        if v - extreme > threshold { direction = 1; extreme = v } else if extreme - v > threshold { direction = -1; extreme = v }
      case 1:
        if v > extreme { extreme = v } else if extreme - v > threshold { count += 1; direction = -1; extreme = v }
      default:
        if v < extreme { extreme = v } else if v - extreme > threshold { count += 1; direction = 1; extreme = v }
      }
    }
    return count
  }

  /// The shape test alone (no ink considered).
  static func isScribbleShape(_ points: [CGPoint], duration: TimeInterval) -> Bool {
    guard points.count >= minPoints else { return false }
    let box = bounds(points)
    let diagonal = hypot(box.width, box.height)
    guard diagonal > 6 else { return false }
    let length = pathLength(points)
    guard length >= minLengthToDiagonal * diagonal else { return false }
    if duration > 0, length / CGFloat(duration) < minSpeed { return false }
    return reversals(points) >= minReversals
  }

  /// Indices (into `strokes`) a scribble erases: those with at least
  /// `coverage` of their points inside the scribble's box. Empty when the
  /// stroke is not a scribble or covers no ink.
  static func targets(scribble points: [CGPoint], duration: TimeInterval, strokes: [[CGPoint]]) -> [Int] {
    guard isScribbleShape(points, duration: duration) else { return [] }
    let box = bounds(points).insetBy(dx: -boxSlack, dy: -boxSlack)
    var hits: [Int] = []
    for (index, stroke) in strokes.enumerated() where !stroke.isEmpty {
      guard bounds(stroke).intersects(box) else { continue }
      let inside = stroke.reduce(0) { $0 + (box.contains($1) ? 1 : 0) }
      if CGFloat(inside) / CGFloat(stroke.count) >= coverage { hits.append(index) }
    }
    return hits
  }
}
