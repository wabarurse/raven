import Foundation
import InkCore

/// Smooth curves through points.
enum CurveSampler {
  /// A centripetal Catmull-Rom spline through the points (it does not loop or overshoot at uneven spacing), sampled at about `spacing` units.
  static func catmullRom(_ points: [Vec2], spacing: Double = 5) -> [Vec2] {
    guard points.count > 2 else { return points }
    var out = [points[0]]
    for i in 0..<(points.count - 1) {
      let p0 = i == 0 ? points[0] * 2 - points[1] : points[i - 1]
      let p1 = points[i], p2 = points[i + 1]
      let p3 = i + 2 < points.count ? points[i + 2] : points[i + 1] * 2 - points[i]
      let length = (p2 - p1).length
      guard length > 1e-9 else { continue }
      let steps = min(max(Int((length / spacing).rounded(.up)), 2), 64)
      let t0 = 0.0
      let t1 = t0 + knot(p0, p1)
      let t2 = t1 + knot(p1, p2)
      let t3 = t2 + knot(p2, p3)
      for s in 1...steps {
        let t = t1 + (t2 - t1) * Double(s) / Double(steps)
        let a1 = blend(p0, p1, t0, t1, t), a2 = blend(p1, p2, t1, t2, t), a3 = blend(p2, p3, t2, t3, t)
        let b1 = blend(a1, a2, t0, t2, t), b2 = blend(a2, a3, t1, t3, t)
        out.append(blend(b1, b2, t1, t2, t))
      }
    }
    return out
  }

  private static func knot(_ a: Vec2, _ b: Vec2) -> Double { max((b - a).length.squareRoot(), 1e-6) }

  private static func blend(_ a: Vec2, _ b: Vec2, _ ta: Double, _ tb: Double, _ t: Double) -> Vec2 {
    guard tb - ta > 1e-12 else { return a }
    let u = (t - ta) / (tb - ta)
    return a * (1 - u) + b * u
  }
}
