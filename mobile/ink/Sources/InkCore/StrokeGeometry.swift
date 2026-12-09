import Foundation
import simd

/// The maths behind the stroke shader, in Double on the CPU: the signed distance from a point to
/// the ink of one segment (the union of the circles swept along the curve) and the coverage a
/// segment contributes to a pixel. The shader (`ShaderSource.strokes`) is a line-by-line port in
/// Float; the unit tests check this version against brute-force sampling, and the same function
/// serves hit-testing for the eraser and the lasso in later steps.
///
/// Distance. With the curve relative to its start, c(t) = 2t q1 + t^2 s (q1 = b - a, s = a - 2b + c),
/// the point p at k = a - p from it, the circle at t is |c(t) + k| - r(t) away from p and the ink
/// is the smallest over t. The nearest centre-line point is a root of
///     G(t) = (k + 2t q1 + t^2 s) . (q1 + t s) = c0 + c1 t + c2 t^2 + c3 t^3
///     c0 = k.q1,  c1 = k.s + 2 q1.q1,  c2 = 3 q1.s,  c3 = s.s
/// G is a cubic, so it is monotone between the roots of G' (a quadratic, solved in closed form
/// with the stable form of the formula). Each monotone piece holds at most one root, found by
/// bisection: no division by the leading coefficient, so straight and nearly straight segments
/// (c3 -> 0, the common case) are as safe as curved ones. The ink is the smallest circle at the roots and at
/// both ends (the ends are the round caps); with a radius that changes slowly along the curve
/// this is the exact distance to the swept circles.
public enum StrokeGeometry {
  /// The parameters worth testing for the smallest circle: both ends and every interior root of G.
  public static func candidateParameters(_ seg: QuadraticSegment, from p: Vec2, bisections: Int = 48) -> [Double] {
    let a = seg.a.point, b = seg.b.point, c = seg.c.point
    let q1 = b - a
    let s = a - 2 * b + c
    let k = a - p
    let c0 = simd_dot(k, q1)
    let c1 = simd_dot(k, s) + 2 * simd_dot(q1, q1)
    let c2 = 3 * simd_dot(q1, s)
    let c3 = simd_dot(s, s)
    func g(_ t: Double) -> Double { ((c3 * t + c2) * t + c1) * t + c0 }

    // Roots of G'(t) = c1 + 2 c2 t + 3 c3 t^2 inside (0, 1): the breakpoints of the monotone pieces.
    var breaks = [0.0]
    let qa = 3 * c3, qb = 2 * c2, qc = c1
    let disc = qb * qb - 4 * qa * qc
    if disc > 0 {
      let root = disc.squareRoot()
      let q = -0.5 * (qb + (qb >= 0 ? root : -root))
      var crit: [Double] = []
      if abs(qa) > 1e-12 { crit.append(q / qa) }
      if abs(q) > 1e-12 { crit.append(qc / q) }
      breaks += crit.filter { $0 > 0 && $0 < 1 }.sorted()
    }
    breaks.append(1)

    var out = [0.0, 1.0]
    for i in 0..<(breaks.count - 1) {
      var lo = breaks[i], hi = breaks[i + 1]
      var glo = g(lo)
      let ghi = g(hi)
      guard glo * ghi < 0 else { continue }
      for _ in 0..<bisections {
        let mid = 0.5 * (lo + hi)
        let gm = g(mid)
        if gm * glo < 0 { hi = mid } else { lo = mid; glo = gm }
      }
      out.append(0.5 * (lo + hi))
    }
    return out
  }

  /// Signed distance (page units) from `p` to the ink of one segment: negative inside.
  public static func signedDistance(_ seg: QuadraticSegment, to p: Vec2) -> Double {
    var best = Double.infinity
    for t in candidateParameters(seg, from: p) {
      best = min(best, simd_length(seg.point(at: t) - p) - seg.radius(at: t))
    }
    return best
  }

  /// Signed distance to a whole stroke.
  public static func signedDistance(_ stroke: Stroke, to p: Vec2) -> Double {
    var best = Double.infinity
    for i in 0..<stroke.segmentCount { best = min(best, signedDistance(stroke.segment(i), to: p)) }
    return best
  }

  /// Fraction of a pixel the ink covers, from the signed distance in device pixels: a one-pixel
  /// linear ramp centred on the edge (what the fragment shader does).
  public static func coverage(distance: Double, pixelsPerUnit: Double) -> Double {
    min(max(0.5 - distance * pixelsPerUnit, 0), 1)
  }

  /// What one segment's instance writes at `p`, so that blending all of a stroke's instances with
  /// "over" gives the stroke's union coverage instead of drawing the joins twice.
  ///
  /// A segment's ink U overlaps its neighbours' only in the circle at the node they share. So each
  /// segment draws (1) the circle at its start node, A, (2) its own body S, defined so that
  /// 1 - (1-A)(1-S)(1-B) = U, i.e. what U has beyond the two end circles, and (3) the circle at its
  /// end node, B, only when it is the last of the stroke: otherwise the next segment draws that
  /// circle as its A. Over-blending the pieces then gives U per segment and the shared circle once.
  /// A dot is its circle alone.
  public static func segmentAlpha(_ seg: QuadraticSegment, isLast: Bool, isDot: Bool, at p: Vec2, pixelsPerUnit px: Double) -> Double {
    let startCircle = coverage(distance: simd_length(seg.a.point - p) - Double(seg.a.r), pixelsPerUnit: px)
    if isDot { return startCircle }
    let endCircle = coverage(distance: simd_length(seg.c.point - p) - Double(seg.c.r), pixelsPerUnit: px)
    let union = coverage(distance: signedDistance(seg, to: p), pixelsPerUnit: px)
    let body = min(max(1 - (1 - union) / max((1 - startCircle) * (1 - endCircle), 1e-5), 0), 1)
    var alpha = 1 - (1 - startCircle) * (1 - body)
    if isLast { alpha = 1 - (1 - alpha) * (1 - endCircle) }
    return alpha
  }
}
