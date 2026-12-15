import Foundation
import simd

/// Everything the stroke builder needs to know, fixed for the length of one stroke.
public struct StrokeBuilderSettings {
  /// The line's width at neutral force, page units. Never scaled by zoom.
  public var thickness: Double
  public var taper: TipTaper
  public var curve: PressureCurve
  /// How far the fitted centre line may stray from the samples, page units.
  public var tolerance: Double
  /// How far the radius the chain draws may stray from the radius at a sample (page units): the fit bounds the
  /// pressure detail as it bounds the line, so a long straight span cannot flatten a press in its middle.
  public var radiusTolerance: Double

  /// The fit's error is 0.2 view points whatever the zoom: finer in page units the further in the
  /// user is zoomed (writing small), never coarser than 0.12 units or finer than 0.02, and never coarser
  /// than half the line's width (a hairline of 0.1 keeps its centre line within 0.05, so a fit error can
  /// never be wider than the line itself; no effect from 0.24 up).
  public static let toleranceInViewPoints = 0.2
  public static let toleranceRange = 0.02...0.12
  /// The radius error is 6 % of the neutral radius, never below 0.01 units.
  public static let radiusToleranceFraction = 0.06
  public static let minimumRadiusTolerance = 0.01

  public init(thickness: Double, taper: TipTaper, curve: PressureCurve, tolerance: Double, radiusTolerance: Double? = nil) {
    self.thickness = thickness
    self.taper = taper
    self.curve = curve
    self.tolerance = tolerance
    self.radiusTolerance = radiusTolerance ?? max(Self.radiusToleranceFraction * thickness / 2, Self.minimumRadiusTolerance)
  }

  public init(configuration: PenConfiguration, zoom: Double) {
    let wanted = Self.toleranceInViewPoints / max(zoom, 1e-6)
    let coarsest = min(Self.toleranceRange.upperBound, max(Self.toleranceRange.lowerBound, configuration.thickness / 2))
    self.init(
      thickness: configuration.thickness, taper: configuration.taper, curve: configuration.curve,
      tolerance: min(max(wanted, Self.toleranceRange.lowerBound), coarsest))
  }
}

/// Samples in, a chain of quadratic segments with a radius per node out, incrementally and deterministically
/// (the same samples always give the same nodes, bit for bit: no clock, no randomness).
///
/// Pipeline, per sample (page units already; the caller maps view points through the camera of the sample's time):
///
/// 1. *Dead zone.* A sample closer than `minimumStep` (half the tolerance) to the last accepted one is dropped, so a
///    still pen adds nothing and sensor jitter below the tolerance never reaches the fit. (A stroke that never
///    leaves its first point is a dot, sized by the strongest force seen.) A sample far from the last one is
///    preceded by interpolated ones, so no span is longer than `maximumSpanChord` (the renderer's quads stay small).
/// 2. *Fit, instead of a smoothing filter.* The centre line is a chain of quadratic Beziers whose end nodes are
///    samples. The open span (the newest) is refitted as each sample arrives: least squares for its control node, with
///    the entering tangent kept (C1 joins) when that still fits within `tolerance`, free otherwise. While it
///    fits, it grows; when it does not, it closes at the previous sample, or, if the span just turned a corner (a
///    change of direction of `cornerAngle` or more over `cornerWindow`), exactly at the corner, with the tangent
///    released so the corner stays sharp. Jitter smaller than the tolerance is absorbed by the fit: there is no
///    filter, so nothing lags and nothing rounds. Error bound: every accepted sample is within `tolerance`
///    of the centre line (checked at five points around each sample's parameter), and a dropped one within
///    `minimumStep` of an accepted one: at most 1.5 x tolerance from any input.
/// 3. *Radius per node* = thickness / 2 x the pressure curve (force smoothed along the stroke over half a
///    thickness, so a noisy sensor does not ripple the width; speed for input with no force) x the taper at
///    both ends. The control node's radius is chosen so the radius along the segment passes through the
///    radius at the middle sample. The fit bounds this too: a span only grows while the radius its quadratic draws
///    at every interior sample is within `radiusTolerance` (6 % of the neutral radius, at least 0.01 units) of the
///    radius that sample asks for, so pressure detail survives on a long straight span (it used to be lost within
///    the 24 units a span may run); a span that fails is closed one sample earlier, like one that strays from the line.
///
/// Stability. A closed span's *positions* never change. Radii change only (a) within `TipTaper.length` of the
/// head, because a line is drawn as if the pen lifted now (so lifting changes nothing), and (b) while a force
/// estimate is outstanding (at most `estimateTimeout`). A span is frozen (its nodes final, its samples dropped)
/// once both are past; the "tail" the live stroke may still change is therefore the open span (at most
/// `maximumSpanChord` and `maximumSpanSamples`), the closed spans not yet frozen, and the taper length.
public struct StrokeBuilder {
  public let settings: StrokeBuilderSettings

  // MARK: Constants (named, so the plan can state them)
  public static let maximumSpanChord = 24.0
  public static let maximumSpanSamples = 96
  public static let maximumSpanArc = 40.0
  public static let cornerAngle = 0.9
  public static let estimateTimeout = 0.5
  public static let pressureSmoothingInWidths = 0.5
  public static let speedSmoothing = 0.35
  public static let minimumRadius = 0.03
  /// Offsets in curve parameter around a sample's own where the fit looks for the nearest point of the curve.
  static let errorProbes: [Double] = [-0.06, -0.03, 0, 0.03, 0.06]

  /// Never zero (two samples on one point would have no arc between them to fit).
  var minimumStep: Double { max(settings.tolerance * 0.5, 1e-6) }
  var cornerWindow: Double { max(0.5, 0.35 * settings.thickness) }

  struct Raw {
    var p: Vec2
    var arc: Double
    var time: TimeInterval
    var force: Double
    var hasForce: Bool
    var pressure: Double
    var speed: Double
    var altitude: Double
    var estimationIndex: Int?
    var resolved: Bool
  }

  struct Closed {
    var start: Int
    var end: Int
    var control: Vec2
  }

  private var raw: [Raw] = []
  /// The absolute index (since the stroke began) of `raw[0]`.
  private var base = 0
  private var frozen: [StrokeNode] = []
  private var closed: [Closed] = []
  private var openStart = 0
  private var openControl: Vec2?
  private var tangent: Vec2?

  public init(settings: StrokeBuilderSettings) { self.settings = settings }

  // MARK: State

  public var isEmpty: Bool { raw.isEmpty }
  /// Nodes that can no longer change (a prefix of `nodes()`).
  public var stableNodeCount: Int { frozen.count }
  /// How far along the stroke the head is, page units.
  public var length: Double { raw.last?.arc ?? 0 }
  /// A stroke that has not left its first point.
  public var isDot: Bool { raw.count == 1 && base == 0 }

  // MARK: Input

  /// Adds samples in time order.
  public mutating func append(_ samples: [PenSample]) {
    for s in samples { add(s, freeze: true) }
  }

  /// A late force for the sample that carried `estimationIndex`. False if that sample is gone (frozen, or dropped).
  @discardableResult
  public mutating func updateForce(estimationIndex: Int, force: Double) -> Bool {
    guard let i = raw.lastIndex(where: { $0.estimationIndex == estimationIndex }), !(i == 0 && base > 0) else { return false }
    raw[i].force = force
    raw[i].hasForce = true
    raw[i].resolved = true
    raw[i].estimationIndex = nil
    recomputePressure(from: i)
    return true
  }

  // MARK: Output

  /// The chain as it would be if the pen lifted now: end, control, end, ... (a single node for a dot).
  public func nodes() -> [StrokeNode] {
    guard !raw.isEmpty else { return [] }
    if isDot { return [dotNode()] }
    var out = frozen
    if frozen.isEmpty { out.append(node(at: 0)) }
    for c in closed { emit(c.start, c.end, c.control, into: &out) }
    if let control = openControl { emit(openStart, base + raw.count - 1, control, into: &out) }
    return out
  }

  /// The same with the predicted samples added: a provisional tail. The builder itself is not changed, so
  /// the prediction is replaced by the next call and never becomes part of the stroke.
  public func nodes(adding predicted: [PenSample]) -> [StrokeNode] {
    guard !predicted.isEmpty, !raw.isEmpty else { return nodes() }
    var copy = self
    for s in predicted { copy.add(s, freeze: false) }
    return copy.nodes()
  }

  // MARK: Adding a sample

  private mutating func add(_ s: PenSample, freeze: Bool) {
    if let head = raw.last {
      let d = simd_length(s.point - head.p)
      if d > Self.maximumSpanChord {
        let from = PenSample(point: head.p, time: head.time, force: head.force, hasForce: head.hasForce, altitude: head.altitude)
        let n = Int((d / Self.maximumSpanChord).rounded(.up))
        for i in 1..<n {
          let t = Double(i) / Double(n)
          var mid = PenSample(point: from.point + (s.point - from.point) * t, time: from.time + (s.time - from.time) * t)
          mid.force = from.force + (s.force - from.force) * t
          mid.hasForce = s.hasForce
          mid.altitude = s.altitude
          mid.azimuth = s.azimuth
          accept(mid, freeze: freeze)
        }
      }
    }
    accept(s, freeze: freeze)
  }

  private mutating func accept(_ s: PenSample, freeze: Bool) {
    guard let head = raw.last else {
      raw.append(Raw(
        p: s.point, arc: 0, time: s.time, force: s.force, hasForce: s.hasForce, pressure: s.force, speed: 0,
        altitude: s.altitude, estimationIndex: s.estimationIndex, resolved: s.estimationIndex == nil))
      return
    }
    let d = simd_length(s.point - head.p)
    if d < minimumStep {
      // Still on its first point: a tap. The strongest force it presses with sizes the dot.
      if raw.count == 1, base == 0, s.hasForce, s.force > raw[0].force {
        raw[0].force = s.force
        raw[0].hasForce = true
        raw[0].pressure = s.force
      }
      return
    }
    let dt = s.time - head.time
    let instant = dt > 1e-6 ? d / dt : head.speed
    var next = Raw(
      p: s.point, arc: head.arc + d, time: s.time, force: s.force, hasForce: s.hasForce, pressure: s.force,
      speed: head.speed + (instant - head.speed) * Self.speedSmoothing, altitude: s.altitude,
      estimationIndex: s.estimationIndex, resolved: s.estimationIndex == nil)
    next.pressure = smoothed(next, after: head)
    raw.append(next)
    refit()
    if freeze { freezeSettled() }
  }

  /// Force smoothed along the stroke: each sample pulls the running value towards its force by 1 - exp(-d / L),
  /// L half a thickness of arc length (so the smoothing is the same on the page at any speed).
  private func smoothed(_ r: Raw, after previous: Raw) -> Double {
    guard r.hasForce else { return 0 }
    guard previous.hasForce else { return r.force }
    let length = max(Self.pressureSmoothingInWidths * settings.thickness, 0.2)
    let alpha = 1 - exp(-(r.arc - previous.arc) / length)
    return previous.pressure + (r.force - previous.pressure) * alpha
  }

  private mutating func recomputePressure(from i: Int) {
    if i == 0 { raw[0].pressure = raw[0].force }
    for j in max(i, 1)..<raw.count { raw[j].pressure = smoothed(raw[j], after: raw[j - 1]) }
  }

  // MARK: Fitting

  private func p(_ abs: Int) -> Vec2 { raw[abs - base].p }
  private func arc(_ abs: Int) -> Double { raw[abs - base].arc }

  /// Grows the open span to the newest sample, closing spans while it does not fit.
  private mutating func refit() {
    while true {
      let s = openStart
      let e = base + raw.count - 1
      guard e > s else { openControl = nil; return }
      if let fitted = fit(s, e), fitted.error <= settings.tolerance, withinLimits(s, e), radiusError(s, e) <= settings.radiusTolerance {
        openControl = fitted.control
        return
      }
      let split = chooseSplit(s, e)
      closeSpan(to: split.index, atCorner: split.corner)
    }
  }

  private func withinLimits(_ s: Int, _ e: Int) -> Bool {
    if e - s == 1 { return true }
    return e - s + 1 <= Self.maximumSpanSamples
      && simd_length(p(e) - p(s)) <= Self.maximumSpanChord
      && arc(e) - arc(s) <= Self.maximumSpanArc
  }

  /// Where the span that no longer fits ends: at the sharpest corner among its samples if there is one, else at the
  /// sample before the newest.
  private func chooseSplit(_ s: Int, _ e: Int) -> (index: Int, corner: Bool) {
    guard e - s >= 2 else { return (e - 1, false) }
    let w = cornerWindow
    var best = e - 1
    var bestAngle = Self.cornerAngle
    var corner = false
    for k in (s + 1)...(e - 1) {
      var j = k - 1
      while j > s && arc(k) - arc(j) < w { j -= 1 }
      var m = k + 1
      while m < e && arc(m) - arc(k) < w { m += 1 }
      // The span fails as soon as one sample has turned the corner, so the window after the corner may be
      // short (as little as two tolerances: well above sensor jitter, which the fit absorbs anyway).
      guard arc(k) - arc(j) >= 0.5 * w, arc(m) - arc(k) >= min(0.5 * w, 2 * settings.tolerance) else { continue }
      let a = p(k) - p(j), b = p(m) - p(k)
      let denominator = simd_length(a) * simd_length(b)
      guard denominator > 1e-12 else { continue }
      let angle = acos(min(max(simd_dot(a, b) / denominator, -1), 1))
      if angle >= bestAngle {
        bestAngle = angle
        best = k
        corner = true
      }
    }
    return (best, corner)
  }

  private mutating func closeSpan(to requested: Int, atCorner requestedCorner: Bool) {
    let s = openStart
    var end = requested
    var corner = requestedCorner
    var fitted = fit(s, end)
    if corner, (fitted?.error ?? .infinity) > settings.tolerance * 1.5 {
      // The corner's own span is not a good fit (rare): fall back to closing before the newest sample.
      end = base + raw.count - 2
      corner = false
      fitted = fit(s, end)
    }
    let control = fitted?.control ?? (p(s) + p(end)) / 2
    closed.append(Closed(start: s, end: end, control: control))
    if corner {
      tangent = nil
    } else {
      let direction = p(end) - control
      let length = simd_length(direction)
      tangent = length > 1e-9 ? direction / length : nil
    }
    openStart = end
    openControl = nil
  }

  /// Least-squares control node for the span from sample `s` to `e` (end nodes fixed at the samples,
  /// samples parametrised by arc length), and the largest distance of an interior sample to the curve.
  private func fit(_ s: Int, _ e: Int) -> (control: Vec2, error: Double)? {
    guard e > s else { return nil }
    let p0 = p(s), p1 = p(e)
    let total = arc(e) - arc(s)
    guard total > 1e-12 else { return nil }
    let free = (p0 + p1) / 2
    if e - s == 1 {
      guard let t = tangent else { return (free, 0) }
      let lambda = max(0.5 * simd_dot(p1 - p0, t), 0.25 * simd_length(p1 - p0))
      return (p0 + t * lambda, 0)
    }
    var sbb = 0.0
    var sr = Vec2.zero
    var srt = 0.0
    for i in (s + 1)..<e {
      let t = (arc(i) - arc(s)) / total
      let u = 1 - t
      let b = 2 * t * u
      let r = p(i) - p0 * (u * u + b) - p1 * (t * t)
      sbb += b * b
      sr += r * b
      if let tan = tangent { srt += b * simd_dot(r, tan) }
    }
    // r = (control - p0) * b, so the least-squares solution is an offset from p0.
    let unconstrained = sbb > 1e-12 ? p0 + sr / sbb : free
    guard let tan = tangent else { return (unconstrained, error(of: unconstrained, s, e)) }
    let chord = simd_length(p1 - p0)
    let lambda = min(max(sbb > 1e-12 ? srt / sbb : 0.5 * simd_dot(p1 - p0, tan), 0.05 * chord), 1.2 * chord)
    let constrained = p0 + tan * lambda
    let ec = error(of: constrained, s, e)
    if ec <= settings.tolerance { return (constrained, ec) }
    let eu = error(of: unconstrained, s, e)
    if eu <= settings.tolerance || eu < ec { return (unconstrained, eu) }
    return (constrained, ec)
  }

  private func error(of control: Vec2, _ s: Int, _ e: Int) -> Double {
    let p0 = p(s), p1 = p(e)
    let total = arc(e) - arc(s)
    var worst = 0.0
    for i in (s + 1)..<e {
      let t0 = (arc(i) - arc(s)) / total
      var nearest = Double.infinity
      for dt in Self.errorProbes {
        let t = min(max(t0 + dt, 0), 1)
        let u = 1 - t
        let q = p0 * (u * u) + control * (2 * u * t) + p1 * (t * t)
        nearest = min(nearest, simd_length(q - p(i)))
      }
      worst = max(worst, nearest)
    }
    return worst
  }

  // MARK: Freezing

  private mutating func freezeSettled() {
    while let first = closed.first {
      let endIndex = first.end - base
      let head = raw[raw.count - 1].arc
      // Past the head's taper, and past the short-stroke fade (both change radii behind the head).
      guard head - raw[endIndex].arc >= settings.taper.length, head >= shortStrokeLength else { break }
      let now = raw[raw.count - 1].time
      var settled = true
      for i in 0...endIndex where !raw[i].resolved && now - raw[i].time <= Self.estimateTimeout {
        settled = false
        break
      }
      guard settled else { break }
      if frozen.isEmpty { frozen.append(node(at: base)) }
      emit(first.start, first.end, first.control, into: &frozen)
      closed.removeFirst()
      if endIndex > 0 {
        raw.removeFirst(endIndex)
        base += endIndex
      }
    }
  }

  // MARK: Emitting spans

  /// Appends the span from sample `s` to `e` (control node `control`) as control, end, ... nodes. A span that
  /// straddles where a taper begins or ends is cut there (de Casteljau: the curve is exactly the same), so the
  /// radius, which is a quadratic along each segment, follows the taper over the taper's own length instead of
  /// being stretched over half the span (a long straight span made a start taper several times too long and a
  /// bulge past the full width after it).
  private func emit(_ s: Int, _ e: Int, _ control: Vec2, into out: inout [StrokeNode]) {
    let a0 = arc(s), a1 = arc(e)
    let total = a1 - a0
    let cuts = cutArcs(s, e)
    guard !cuts.isEmpty else {
      out.append(StrokeNode(control, radius: controlRadius(a0, a1, radius(at: s), radius(at: e))))
      out.append(node(at: e))
      return
    }
    // Cut the quadratic p0, c, p2 at each parameter, left to right.
    var p0 = p(s), c = control
    let p2 = p(e)
    var from = a0
    var rFrom = radius(at: s)
    var tFrom = 0.0
    for b in cuts {
      let tGlobal = (b - a0) / total
      let t = (tGlobal - tFrom) / (1 - tFrom)
      let q0 = p0 + (c - p0) * t
      let q1 = c + (p2 - c) * t
      let m = q0 + (q1 - q0) * t
      let rb = radius(atArc: b)
      out.append(StrokeNode(q0, radius: controlRadius(from, b, rFrom, rb)))
      out.append(StrokeNode(m, radius: rb))
      p0 = m
      c = q1
      from = b
      rFrom = rb
      tFrom = tGlobal
    }
    let rEnd = radius(at: e)
    out.append(StrokeNode(c, radius: controlRadius(from, a1, rFrom, rEnd)))
    out.append(node(at: e))
  }

  /// The arc lengths inside the span from `s` to `e` where a taper begins or ends: the span is cut there.
  private func cutArcs(_ s: Int, _ e: Int) -> [Double] {
    let a0 = arc(s), a1 = arc(e)
    let total = a1 - a0
    let length = settings.taper.length
    guard length > 0, total > 0 else { return [] }
    let margin = max(minimumStep, 0.05 * total)
    let head = raw[raw.count - 1].arc
    var cuts: [Double] = []
    for b in [length, head - length] where b > a0 + margin && b < a1 - margin && !cuts.contains(b) { cuts.append(b) }
    return cuts.sorted()
  }

  /// The largest difference, over the samples strictly inside the span from `s` to `e`, between the radius the
  /// emitted chain draws there and the radius the sample asks for. The chain's radius along a segment is the
  /// quadratic through (r0, control radius, r1) at the sample's arc fraction (the parameter the line fit uses too).
  private func radiusError(_ s: Int, _ e: Int) -> Double {
    guard e - s >= 2 else { return 0 }
    let marks = [arc(s)] + cutArcs(s, e) + [arc(e)]
    var worst = 0.0
    var i = s + 1
    for k in 0..<(marks.count - 1) {
      let from = marks[k], to = marks[k + 1]
      let rFrom = k == 0 ? radius(at: s) : radius(atArc: from)
      let rTo = k == marks.count - 2 ? radius(at: e) : radius(atArc: to)
      let rc = controlRadius(from, to, rFrom, rTo)
      let length = max(to - from, 1e-12)
      while i < e && arc(i) <= to {
        let t = (arc(i) - from) / length
        let u = 1 - t
        let model = rFrom * u * u + 2 * rc * u * t + rTo * t * t
        worst = max(worst, abs(model - radius(at: i)))
        i += 1
      }
    }
    return worst
  }

  // MARK: Radii

  /// A stroke shorter than this (page units) fades its tapers out towards none, so a dot pressed with a little
  /// movement looks like the dot a still tap makes rather than a tapered speck half its size.
  var shortStrokeLength: Double { settings.thickness }

  /// The width the force (or speed) asks for at a sample, before tapering.
  private func untapered(_ r: Raw) -> Double {
    let input = PressureInput(force: r.pressure, hasForce: r.hasForce, speed: r.speed, altitude: r.altitude)
    return settings.thickness / 2 * settings.curve.widthFactor(input)
  }

  /// Both tapers at `arc` along the stroke, the head being where the pen is now.
  private func taperFactor(atArc a: Double) -> Double {
    let head = raw[raw.count - 1].arc
    let factor = settings.taper.factor(atDistanceFromEnd: a) * settings.taper.factor(atDistanceFromEnd: head - a)
    let fade = min(max(head / shortStrokeLength, 0), 1)
    return 1 - (1 - factor) * fade
  }

  private func radius(at abs: Int, round: Bool = false) -> Double {
    let r = raw[abs - base]
    let factor = round ? 1 : taperFactor(atArc: r.arc)
    return max(untapered(r) * factor, Self.minimumRadius)
  }

  /// The radius at any arc length among the samples still held (the force is interpolated between samples).
  private func radius(atArc a: Double) -> Double {
    var lo = 0, hi = raw.count - 1
    while hi - lo > 1 {
      let mid = (lo + hi) / 2
      if raw[mid].arc <= a { lo = mid } else { hi = mid }
    }
    let r0 = untapered(raw[lo]), r1 = untapered(raw[hi])
    let span = raw[hi].arc - raw[lo].arc
    let u = span > 1e-12 ? min(max((a - raw[lo].arc) / span, 0), 1) : 0
    return max((r0 + (r1 - r0) * u) * taperFactor(atArc: a), Self.minimumRadius)
  }

  private func node(at abs: Int) -> StrokeNode { StrokeNode(raw[abs - base].p, radius: radius(at: abs)) }

  /// A tap: a round dot, no taper.
  private func dotNode() -> StrokeNode { StrokeNode(raw[0].p, radius: radius(at: 0, round: true)) }

  /// The control radius of a segment from arc `a0` (radius `r0`) to `a1` (radius `r1`): the radius along the
  /// segment passes through the radius at the middle of it.
  private func controlRadius(_ a0: Double, _ a1: Double, _ r0: Double, _ r1: Double) -> Double {
    let rm = radius(atArc: (a0 + a1) / 2)
    return min(max(2 * rm - (r0 + r1) / 2, Self.minimumRadius), 2 * max(r0, r1, rm))
  }
}
