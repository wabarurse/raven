import Foundation

/// The visible stretches of a path: PencilKit's `maskedPathRanges` are intervals of the path's parameter (control point i is at i, between two points it is
/// fractional). A stretch becomes the control points inside it plus a point at each fractional end (linear between its neighbours, whose error is below
/// the spacing of the points). Pure, so it is tested without PencilKit.
public enum PathSlicer {
  public static func runs(of points: [DecodedPoint], visible: [ClosedRange<Double>]) -> [[DecodedPoint]] {
    guard !points.isEmpty else { return [] }
    let last = Double(points.count - 1)
    let ranges = visible.filter { $0.upperBound >= 0 && $0.lowerBound <= last }.sorted { $0.lowerBound < $1.lowerBound }
    var out: [[DecodedPoint]] = []
    for range in ranges {
      let lo = max(range.lowerBound, 0), hi = min(range.upperBound, last)
      guard lo <= hi else { continue }
      var run: [DecodedPoint] = []
      if lo != lo.rounded(.down) { run.append(point(at: lo, in: points)) }
      var i = Int(lo.rounded(.up))
      while Double(i) <= hi { run.append(points[i]); i += 1 }
      if hi != hi.rounded(.down) { run.append(point(at: hi, in: points)) }
      if !run.isEmpty { out.append(run) }
    }
    return out
  }

  static func point(at t: Double, in points: [DecodedPoint]) -> DecodedPoint {
    let i = min(max(Int(t.rounded(.down)), 0), points.count - 1)
    let j = min(i + 1, points.count - 1)
    let f = t - Double(i)
    let a = points[i], b = points[j]
    func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * f }
    return DecodedPoint(x: mix(a.x, b.x), y: mix(a.y, b.y), width: mix(a.width, b.width), height: mix(a.height, b.height), force: mix(a.force, b.force), azimuth: mix(a.azimuth, b.azimuth))
  }
}
