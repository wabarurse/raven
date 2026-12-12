import Foundation
import simd

/// The lasso's area as a closed polygon (page units): the loop the user drew, joined from its last point back to its first by a straight
/// line when it was not complete. The same shape selects (`LassoMask` fills it), is drawn dashed after the lift, and answers "is this
/// touch inside the selected area". Pure functions over point lists.
public enum LassoOutline {
  /// The polygon's points thinned (Douglas-Peucker) so that none of the dropped ones is more than `tolerance` from the result. The
  /// polygon is closed, so the segment from the last point to the first is part of the shape and is never dropped.
  public static func simplified(_ points: [Vec2], tolerance: Double) -> [Vec2] {
    guard points.count > 3 else { return points }
    var keep = [Bool](repeating: false, count: points.count)
    keep[0] = true
    keep[points.count - 1] = true
    var stack = [(0, points.count - 1)]
    while let (first, last) = stack.popLast() {
      guard last > first + 1 else { continue }
      var worst = 0.0, at = -1
      for i in (first + 1)..<last {
        let d = distance(from: points[i], toSegment: points[first], points[last])
        if d > worst { worst = d; at = i }
      }
      if at >= 0, worst > tolerance {
        keep[at] = true
        stack.append((first, at))
        stack.append((at, last))
      }
    }
    var out: [Vec2] = []
    for i in points.indices where keep[i] { out.append(points[i]) }
    return out
  }

  /// A rectangle as a polygon (top-left, top-right, bottom-right, bottom-left).
  public static func rectangle(_ r: Rect) -> [Vec2] {
    [Vec2(r.minX, r.minY), Vec2(r.maxX, r.minY), Vec2(r.maxX, r.maxY), Vec2(r.minX, r.maxY)]
  }

  public static func bounds(of polygon: [Vec2]) -> Rect? {
    guard var lo = polygon.first else { return nil }
    var hi = lo
    for p in polygon { lo = Vec2(min(lo.x, p.x), min(lo.y, p.y)); hi = Vec2(max(hi.x, p.x), max(hi.y, p.y)) }
    return Rect(origin: lo, size: hi - lo)
  }

  /// Inside the closed polygon by the non-zero winding rule (what `LassoMask` fills): a loop that crosses itself holds every lobe.
  public static func contains(_ p: Vec2, in polygon: [Vec2]) -> Bool {
    guard polygon.count >= 3 else { return false }
    var winding = 0
    var a = polygon[polygon.count - 1]
    for b in polygon {
      if a.y <= p.y {
        if b.y > p.y, cross(a, b, p) > 0 { winding += 1 }
      } else if b.y <= p.y, cross(a, b, p) < 0 {
        winding -= 1
      }
      a = b
    }
    return winding != 0
  }

  /// How far `p` is from the closed boundary of the polygon.
  public static func distance(from p: Vec2, to polygon: [Vec2]) -> Double {
    guard var a = polygon.last else { return .infinity }
    var best = Double.infinity
    for b in polygon {
      best = min(best, distance(from: p, toSegment: a, b))
      a = b
    }
    return best
  }

  private static func cross(_ a: Vec2, _ b: Vec2, _ p: Vec2) -> Double { (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y) }

  private static func distance(from p: Vec2, toSegment a: Vec2, _ b: Vec2) -> Double {
    let d = b - a
    let length2 = simd_dot(d, d)
    guard length2 > 1e-18 else { return simd_length(p - a) }
    let t = min(max(simd_dot(p - a, d) / length2, 0), 1)
    return simd_length(p - (a + d * t))
  }
}
