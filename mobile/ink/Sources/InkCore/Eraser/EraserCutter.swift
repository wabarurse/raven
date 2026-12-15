import Foundation
import simd

/// The area an eraser sweeps between two samples, in page units: a disc at `a` when `a == b` (a tap, the first sample), else
/// the capsule of radius `radius` around the segment from `a` to `b`, so a fast move leaves no gap between samples.
public struct EraserCapsule: Equatable {
  public var a: Vec2
  public var b: Vec2
  public var radius: Double

  public init(a: Vec2, b: Vec2, radius: Double) {
    self.a = a
    self.b = b
    self.radius = radius
  }

  public init(at p: Vec2, radius: Double) { self.init(a: p, b: p, radius: radius) }

  /// Everything the capsule covers.
  public var bounds: Rect {
    let lo = Vec2(min(a.x, b.x) - radius, min(a.y, b.y) - radius)
    let hi = Vec2(max(a.x, b.x) + radius, max(a.y, b.y) + radius)
    return Rect(origin: lo, size: hi - lo)
  }

  /// The distance from `p` to the segment from `a` to `b` (the capsule's axis).
  public func distanceToAxis(_ p: Vec2) -> Double {
    let d = b - a
    let len2 = simd_dot(d, d)
    if len2 < 1e-18 { return simd_length(p - a) }
    let t = min(max(simd_dot(p - a, d) / len2, 0), 1)
    return simd_length(p - (a + d * t))
  }

  /// The same area moved by `offset` (into another page's own coordinates).
  public func translated(by offset: Vec2) -> EraserCapsule { EraserCapsule(a: a + offset, b: b + offset, radius: radius) }
}

/// How the eraser decides and cuts. Every number is stated here; the plan (§13) explains the choices.
public struct EraserRules: Equatable {
  /// A stroke the eraser reaches by less than this (page units: the ink's edge inside the eraser's edge) is left alone: a
  /// graze does not cut a stroke in two or leave a sliver. The tool sets it to 0.4 view points at the zoom of the sample
  /// (so at most 0.4 px of ink stays inside the ring, whatever the zoom), clamped to 0.02...0.3 units.
  public var graze: Double
  /// A piece whose centre line is shorter than this (page units) and than half its largest radius is dropped: a speck left
  /// at the ring's edge is not worth a stroke of its own.
  public var minimumFragmentLength: Double

  public static let grazeInViewPoints = 0.4
  public static let grazeRange = 0.02...0.3
  public static let defaultMinimumFragmentLength = 0.4

  public init(graze: Double = 0.1, minimumFragmentLength: Double = EraserRules.defaultMinimumFragmentLength) {
    self.graze = graze
    self.minimumFragmentLength = minimumFragmentLength
  }

  public static func rules(zoom: Double) -> EraserRules {
    EraserRules(graze: min(max(grazeInViewPoints / max(zoom, 1e-6), grazeRange.lowerBound), grazeRange.upperBound))
  }
}

/// What erasing did to one stroke.
public enum EraseOutcome: Equatable {
  /// The eraser did not reach it (or only grazed it).
  case untouched
  /// Nothing of it is left (stroke mode, or every piece was erased or too short).
  case removed
  /// The pieces that remain, in drawing order, each a chain of nodes (never empty).
  case cut([[StrokeNode]])
}

/// Cuts strokes where an eraser's swept area overlaps their ink (precise mode) or decides they are touched (stroke mode).
///
/// **What is erased.** A stroke is the union of the circles swept along its centre line c(t) with radius r(t). The circle at
/// t meets the eraser's capsule (radius R, axis from a to b) exactly when f(t) = distance(c(t), axis) - R - r(t) is negative: the
/// test inflates the ink by the capsule's radius and asks for the sign of a distance at the circle's centre (review F4: no far,
/// upper-bound distance is ever compared). The erased parameters are where f < 0, found per quadratic segment by sampling
/// and bisecting the sign changes (to 1e-9 in t). What remains is the complement: **the remaining pieces hold no ink inside
/// the capsule** (each circle that is kept lies outside it, tangent at the cut) and the ink removed beyond the capsule is at
/// most one stroke radius of centre line at each cut (the cut end's round cap is outside the eraser).
///
/// **The pieces** are sub-curves of the same quadratics: de Casteljau on the segment (x, y, radius) as a whole, so the curve
/// and the radius profile (pressure, taper) are exactly the original's over the kept parameters; whole segments keep their
/// original nodes bit for bit. A cut end is a round cap with the original's radius there (the shape model's cap): a cut
/// through a taper leaves the radius the taper had at that point (a blunt round end), and a piece that holds an original tip
/// keeps its taper. Pieces keep the stroke's colour; the caller gives them ids.
///
/// **Rules.** (1) Graze: the capsule must reach the ink by `rules.graze` (the most negative f must be below -graze) for the
/// stroke to be cut; otherwise it is left untouched, so no sliver or hairline gap appears. (2) A piece whose centre line is
/// shorter than max(`minimumFragmentLength`, half its largest radius) is dropped. (3) A dot is a circle: removed if the
/// capsule reaches it by more than the graze.
public enum EraserCutter {
  /// Decides what the capsules (all swept since the last decision, page units) do to `stroke`.
  public static func erase(_ stroke: Stroke, with capsules: [EraserCapsule], rules: EraserRules, mode: EraserMode) -> EraseOutcome {
    guard !capsules.isEmpty, !stroke.nodes.isEmpty else { return .untouched }
    if stroke.isDot {
      let n = stroke.nodes[0]
      var depth = -Double.infinity
      for c in capsules { depth = max(depth, c.radius + Double(n.r) - c.distanceToAxis(n.point)) }
      return depth > rules.graze ? .removed : .untouched
    }
    let spans = erasedSpans(of: stroke, capsules: capsules, rules: rules, stopAtFirst: mode == .stroke)
    if spans.isEmpty { return .untouched }
    if mode == .stroke { return .removed }

    // The complement of the erased spans, as intervals of the stroke's global parameter u = segment + t.
    let total = Double(stroke.segmentCount)
    var kept: [(Double, Double)] = []
    var cursor = 0.0
    for s in spans {
      if s.lo > cursor { kept.append((cursor, s.lo)) }
      cursor = max(cursor, s.hi)
    }
    if cursor < total { kept.append((cursor, total)) }

    var pieces: [[StrokeNode]] = []
    for (lo, hi) in kept {
      let nodes = chain(of: stroke, from: lo, to: hi)
      if keepable(nodes, rules: rules) { pieces.append(nodes) }
    }
    return pieces.isEmpty ? .removed : .cut(pieces)
  }

  // MARK: Erased spans

  struct Span {
    var lo: Double
    var hi: Double
    var depth: Double
  }

  /// The erased intervals of u (ascending, merged where they touch), those the capsules reach by more than the graze.
  static func erasedSpans(of stroke: Stroke, capsules: [EraserCapsule], rules: EraserRules, stopAtFirst: Bool) -> [Span] {
    var spans: [Span] = []
    let epsilon = 1e-9
    let smallest = capsules.map { $0.radius }.min() ?? 0
    let boxes = capsules.map { $0.bounds }
    for i in 0..<stroke.segmentCount {
      let seg = stroke.segment(i)
      let sb = seg.bounds
      let live = capsules.indices.filter { sb.intersects(boxes[$0]) }
      if live.isEmpty { continue }
      let found = segmentSpans(seg, capsules: live.map { capsules[$0] }, smallest: smallest, rules: rules)
      for s in found {
        let lo = Double(i) + s.lo, hi = Double(i) + s.hi
        if var last = spans.last, lo <= last.hi + epsilon {
          last.hi = max(last.hi, hi)
          last.depth = max(last.depth, s.depth)
          spans[spans.count - 1] = last
        } else {
          spans.append(Span(lo: lo, hi: hi, depth: s.depth))
        }
      }
      if stopAtFirst, spans.contains(where: { $0.depth > rules.graze }) { return spans.filter { $0.depth > rules.graze } }
    }
    return spans.filter { $0.depth > rules.graze }
  }

  /// The intervals of t in [0, 1] where the circle of the segment meets a capsule: g(t) = min over capsules of
  /// distance(c(t), axis) - R - r(t) is negative. `depth` is how far below zero g goes (sampled).
  static func segmentSpans(_ seg: QuadraticSegment, capsules: [EraserCapsule], smallest: Double, rules: EraserRules) -> [Span] {
    let a = seg.a.point, b = seg.b.point, c = seg.c.point
    let ra = Double(seg.a.r), rb = Double(seg.b.r), rc = Double(seg.c.r)
    func g(_ t: Double) -> Double {
      let u = 1 - t
      let p = a * (u * u) + b * (2 * u * t) + c * (t * t)
      let r = ra * u * u + rb * 2 * u * t + rc * t * t
      var best = Double.infinity
      for capsule in capsules { best = min(best, capsule.distanceToAxis(p) - capsule.radius - r) }
      return best
    }
    let length = simd_length(b - a) + simd_length(c - b)
    let rho = smallest + (ra + rc) / 2
    let spacing = max(0.15, min(0.25 * rho, 0.8 * (2 * rho * max(rules.graze, 0.01)).squareRoot()))
    let steps = min(max(Int((length / spacing).rounded(.up)), 8), 128)
    var values = [Double](repeating: 0, count: steps + 1)
    for k in 0...steps { values[k] = g(Double(k) / Double(steps)) }

    var out: [Span] = []
    var k = 0
    while k <= steps {
      guard values[k] < 0 else { k += 1; continue }
      // An interval of negative samples from k to m; its ends are where g crosses zero (bisected), or the segment's ends.
      var m = k
      var deepest = values[k]
      while m + 1 <= steps, values[m + 1] < 0 { m += 1; deepest = min(deepest, values[m]) }
      let lo = k == 0 ? 0.0 : crossing(g, from: Double(k - 1) / Double(steps), to: Double(k) / Double(steps))
      let hi = m == steps ? 1.0 : crossing(g, from: Double(m) / Double(steps), to: Double(m + 1) / Double(steps))
      out.append(Span(lo: lo, hi: hi, depth: -deepest))
      k = m + 1
    }
    return out
  }

  /// Where the continuous function g changes sign between `x0` and `x1` (the sign differs at the ends).
  private static func crossing(_ g: (Double) -> Double, from x0: Double, to x1: Double) -> Double {
    var lo = x0, hi = x1
    let negativeAtLo = g(lo) < 0
    for _ in 0..<40 {
      let mid = 0.5 * (lo + hi)
      if (g(mid) < 0) == negativeAtLo { lo = mid } else { hi = mid }
    }
    return 0.5 * (lo + hi)
  }

  // MARK: Pieces

  /// The stroke between global parameters `lo` and `hi` (de Casteljau on each partial segment; whole segments keep their nodes).
  static func chain(of stroke: Stroke, from lo: Double, to hi: Double) -> [StrokeNode] {
    let count = stroke.segmentCount
    let first = min(Int(lo.rounded(.down)), count - 1)
    let last = min(max(Int(hi.rounded(.up)) - 1, first), count - 1)
    var out: [StrokeNode] = []
    for i in first...last {
      let t0 = i == first ? lo - Double(i) : 0
      let t1 = i == last ? hi - Double(i) : 1
      let seg = stroke.segment(i)
      let piece = sub(seg, t0: t0 > 1e-12 ? t0 : 0, t1: t1 < 1 - 1e-12 ? t1 : 1)
      if out.isEmpty { out.append(piece.a) }
      out.append(piece.b)
      out.append(piece.c)
    }
    return out
  }

  /// The sub-curve of a quadratic over [t0, t1]: its ends are the curve at t0 and t1 and its control node is the blossom
  /// B(t0, t1), applied to (x, y, radius) together, so the radius profile is exactly the original's over the same parameters.
  /// An untouched end keeps the original node bit for bit.
  static func sub(_ s: QuadraticSegment, t0: Double, t1: Double) -> QuadraticSegment {
    if t0 == 0 && t1 == 1 { return s }
    func at(_ t: Double) -> StrokeNode {
      let u = 1 - t
      return mix(s, u * u, 2 * u * t, t * t)
    }
    let controlWeights = ((1 - t0) * (1 - t1), (1 - t0) * t1 + t0 * (1 - t1), t0 * t1)
    let a = t0 == 0 ? s.a : at(t0)
    let c = t1 == 1 ? s.c : at(t1)
    let b = mix(s, controlWeights.0, controlWeights.1, controlWeights.2)
    return QuadraticSegment(a: a, b: b, c: c)
  }

  private static func mix(_ s: QuadraticSegment, _ wa: Double, _ wb: Double, _ wc: Double) -> StrokeNode {
    StrokeNode(
      x: Float(Double(s.a.x) * wa + Double(s.b.x) * wb + Double(s.c.x) * wc),
      y: Float(Double(s.a.y) * wa + Double(s.b.y) * wb + Double(s.c.y) * wc),
      r: Float(Double(s.a.r) * wa + Double(s.b.r) * wb + Double(s.c.r) * wc))
  }

  /// A piece is kept unless its centre line is shorter than the minimum (and half its largest radius).
  static func keepable(_ nodes: [StrokeNode], rules: EraserRules) -> Bool {
    guard nodes.count >= 3 else { return false }
    var length = 0.0
    var widest = 0.0
    var i = 0
    while i + 2 < nodes.count {
      let a = nodes[i].point, b = nodes[i + 1].point, c = nodes[i + 2].point
      length += (simd_length(c - a) + simd_length(b - a) + simd_length(c - b)) / 2
      widest = max(widest, Double(max(nodes[i].r, max(nodes[i + 1].r, nodes[i + 2].r))))
      i += 2
    }
    return length >= max(rules.minimumFragmentLength, 0.5 * widest)
  }
}
