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
/// both ends (the ends are the round caps).
///
/// With a radius that changes along the curve the nearest centre-line point is not the nearest
/// circle (the circle that touches the edge leans towards the thicker end), so the cubic actually
/// solved is H(t) = G(t) - r(t) r'(t) / 2: the envelope condition (c(t) - p).c'(t) = r'(t) |c(t) - p|
/// taken on the edge, where |c(t) - p| = r(t). H is exact on the ink's edge (where coverage is
/// decided; measured 3e-5 units against 1e-2 for G with r changing 0.3 -> 1.5 over a segment) and
/// an upper bound (never inside-out) elsewhere; with a constant radius H = G.
///
/// Far from the ink the distance is an UPPER BOUND, not the exact distance: H is exact on the edge,
/// but away from it the root found (the circle that touches the edge's envelope) is not the nearest
/// circle, so the value can be larger than the true distance (it is never smaller, and never negative
/// outside). Coverage only needs the edge, so the renderer is exact; a hit test must not compare
/// distances far from the edge. Hit-testing therefore asks "is the distance below the tool's radius"
/// by inflating the stroke's radii by that radius (`touches(_:disc:reach:)`), which turns the
/// question into the sign of the distance near the edge, where it is exact.
public enum StrokeGeometry {
  /// The parameters worth testing for the smallest circle: both ends and every interior root of G.
  public static func candidateParameters(_ seg: QuadraticSegment, from p: Vec2, bisections: Int = 48) -> [Double] {
    let a = seg.a.point, b = seg.b.point, c = seg.c.point
    let q1 = b - a
    let s = a - 2 * b + c
    let k = a - p
    // The radius in the power basis, r(t) = r0 + r1 t + r2 t^2. The ink's edge is where the
    // circle at t touches its envelope: (c(t) - p).c'(t) = r(t) r'(t) |c(t) - p| / r(t), and on the
    // edge |c(t) - p| = r(t), so the root that matters is that of G(t) - r(t) r'(t) / 2 (a cubic too).
    // With a constant radius this is G itself (the nearest centre-line point).
    let r0 = Double(seg.a.r), r1 = 2 * Double(seg.b.r - seg.a.r), r2 = Double(seg.a.r) - 2 * Double(seg.b.r) + Double(seg.c.r)
    let c0 = simd_dot(k, q1) - 0.5 * r0 * r1
    let c1 = simd_dot(k, s) + 2 * simd_dot(q1, q1) - 0.5 * (2 * r0 * r2 + r1 * r1)
    let c2 = 3 * simd_dot(q1, s) - 1.5 * r1 * r2
    let c3 = simd_dot(s, s) - r2 * r2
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
        if gm == 0 { lo = mid; hi = mid; break }  // an exact root (a point square to a straight segment's middle)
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

  /// Whether a disc of radius `reach` centred at `p` touches the ink: the sign test an eraser or a lasso
  /// uses (F4). It inflates every node's radius by `reach` and asks whether `p` is inside, which is the
  /// exact (edge-accurate) region of the distance, instead of comparing a far, upper-bound distance with `reach`.
  public static func touches(_ stroke: Stroke, disc p: Vec2, reach: Double) -> Bool {
    let grown = Float(reach)
    for i in 0..<stroke.segmentCount {
      let seg = stroke.segment(i)
      let inflated = QuadraticSegment(
        a: StrokeNode(x: seg.a.x, y: seg.a.y, r: seg.a.r + grown),
        b: StrokeNode(x: seg.b.x, y: seg.b.y, r: seg.b.r + grown),
        c: StrokeNode(x: seg.c.x, y: seg.c.y, r: seg.c.r + grown))
      let b = inflated.bounds
      if p.x < b.minX || p.x > b.maxX || p.y < b.minY || p.y > b.maxY { continue }
      if signedDistance(inflated, to: p) <= 0 { return true }
    }
    return false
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

  /// The coverage of a whole stroke at `p`: the exact union of its segments' ink. Coverage is a
  /// decreasing function of the distance, so the union's coverage is the largest coverage of any
  /// segment (the smallest distance), however many segments overlap there. This is what the
  /// shader writes: per stroke and per pixel, the largest coverage of its segments, composited once
  /// (see `ShaderSource.strokeBody`). It is the reference of the render tests (the GPU's overshoot and
  /// undershoot against it are asserted) and, with `signedDistance`, the eraser's and the lasso's hit test.
  public static func coverage(of stroke: Stroke, at p: Vec2, pixelsPerUnit px: Double) -> Double {
    let pad = 1 / px
    var best = 0.0
    for i in 0..<stroke.segmentCount {
      let seg = stroke.segment(i)
      let b = seg.bounds
      if p.x < b.minX - pad || p.x > b.maxX + pad || p.y < b.minY - pad || p.y > b.maxY + pad { continue }
      best = max(best, coverage(distance: signedDistance(seg, to: p), pixelsPerUnit: px))
      if best >= 1 { break }
    }
    return best
  }
}
