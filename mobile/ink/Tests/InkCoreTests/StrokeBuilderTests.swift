import XCTest
import simd
@testable import InkCore

/// The stroke builder over recorded or synthetic sample streams: fit error, node count, incremental
/// stability, corners, taps, pressure and sharpness, late force, determinism.
final class StrokeBuilderTests: XCTestCase {
  // MARK: Synthetic input

  func settings(thickness: Double = 2.2, sensitivity: Double = 0.5, sharpness: Double = 0.35, tolerance: Double = 0.1) -> StrokeBuilderSettings {
    let configuration = PenConfiguration(thickness: thickness, colorPacked: 0, pressureSensitivity: sensitivity, tipSharpness: sharpness)
    var s = StrokeBuilderSettings(configuration: configuration, zoom: 1)
    s.tolerance = tolerance
    return s
  }

  /// `count` samples at 240 Hz along `path` (t in 0...1), with a force from `force` (nil: a finger).
  func stream(count: Int, rate: Double = 240, force: ((Double) -> Double)? = { _ in 0.25 }, jitter: Double = 0, seed: UInt64 = 1, path: (Double) -> Vec2) -> [PenSample] {
    var rng = SplitMix64(seed: seed)
    return (0..<count).map { i in
      let t = Double(i) / Double(max(count - 1, 1))
      var p = path(t)
      if jitter > 0 { p += Vec2(rng.uniform(-jitter, jitter), rng.uniform(-jitter, jitter)) }
      return PenSample(point: p, time: 100 + Double(i) / rate, force: force?(t) ?? 0, hasForce: force != nil)
    }
  }

  func circle(radius: Double = 15, count: Int = 600, jitter: Double = 0, force: ((Double) -> Double)? = { _ in 0.25 }) -> [PenSample] {
    stream(count: count, force: force, jitter: jitter) { t in Vec2(50 + radius * cos(t * 2 * .pi * 0.9), 50 + radius * sin(t * 2 * .pi * 0.9)) }
  }

  func build(_ samples: [PenSample], _ s: StrokeBuilderSettings) -> [StrokeNode] {
    var b = StrokeBuilder(settings: s)
    b.append(samples)
    return b.nodes()
  }

  func distance(from p: Vec2, toCentreLineOf nodes: [StrokeNode]) -> Double {
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: nodes)
    guard stroke.segmentCount > 0 else { return nodes.first.map { simd_length($0.point - p) } ?? .infinity }
    var best = Double.infinity
    for seg in stroke.segments {
      var previous = seg.point(at: 0)
      for i in 1...40 {
        let q = seg.point(at: Double(i) / 40)
        // distance from p to the little straight piece previous -> q
        let d = q - previous
        let len2 = simd_dot(d, d)
        let t = len2 > 0 ? min(max(simd_dot(p - previous, d) / len2, 0), 1) : 0
        best = min(best, simd_length(previous + d * t - p))
        previous = q
      }
    }
    return best
  }

  /// The distance from `p` to the chain's centre line, found by a coarse scan and a golden-section refinement per segment.
  func closestDistance(from p: Vec2, to nodes: [StrokeNode]) -> Double {
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: nodes)
    var best = Double.infinity
    for seg in stroke.segments {
      var bestT = 0.0, bestD = Double.infinity
      for i in 0...64 {
        let t = Double(i) / 64
        let d = simd_length(seg.point(at: t) - p)
        if d < bestD { bestD = d; bestT = t }
      }
      var lo = max(bestT - 1.0 / 64, 0), hi = min(bestT + 1.0 / 64, 1)
      for _ in 0..<40 {
        let m1 = lo + (hi - lo) * 0.382, m2 = lo + (hi - lo) * 0.618
        if simd_length(seg.point(at: m1) - p) < simd_length(seg.point(at: m2) - p) { hi = m2 } else { lo = m1 }
      }
      best = min(best, bestD, simd_length(seg.point(at: (lo + hi) / 2) - p))
    }
    return best
  }

  // MARK: Fit

  func testEverySampleIsWithinTheStatedToleranceOfTheFittedLine() {
    for jitter in [0.0, 0.03] {
      let samples = circle(jitter: jitter)
      let s = settings(tolerance: 0.1)
      let nodes = build(samples, s)
      var worst = 0.0
      for sample in samples { worst = max(worst, distance(from: sample.point, toCentreLineOf: nodes)) }
      // Documented bound: 1.5 x tolerance from any input, plus the dense sampling of the check.
      XCTAssertLessThanOrEqual(worst, 1.5 * s.tolerance + 0.01, "jitter \(jitter)")
    }
  }

  func testTheChainHasFarFewerNodesThanSamples() {
    let samples = circle()
    let nodes = build(samples, settings())
    XCTAssertEqual(nodes.count % 2, 1, "end, control, ..., end")
    XCTAssertLessThan(nodes.count, samples.count / 4, "\(nodes.count) nodes for \(samples.count) samples")
  }

  func testNodesAreSmoothWhereTheInputIsSmooth() {
    // C1 joins: the directions into and out of every interior end node agree to within a few degrees.
    let nodes = build(circle(radius: 20), settings())
    var worst = 0.0
    var i = 2
    while i + 2 < nodes.count {
      let a = nodes[i].point - nodes[i - 1].point, b = nodes[i + 1].point - nodes[i].point
      worst = max(worst, acos(min(max(simd_dot(a, b) / (simd_length(a) * simd_length(b)), -1), 1)))
      i += 2
    }
    XCTAssertLessThan(worst, 0.15, "the largest kink in a smooth stroke is \(worst) rad")
  }

  func testDeterminismAndTheBatchSizeDoNotMatter() {
    let samples = circle(jitter: 0.02)
    let s = settings()
    let whole = build(samples, s)
    XCTAssertEqual(whole, build(samples, s), "the same samples give the same nodes")
    var one = StrokeBuilder(settings: s)
    for sample in samples { one.append([sample]) }
    var threes = StrokeBuilder(settings: s)
    for start in stride(from: 0, to: samples.count, by: 3) { threes.append(Array(samples[start..<min(start + 3, samples.count)])) }
    XCTAssertEqual(one.nodes(), whole)
    XCTAssertEqual(threes.nodes(), whole)
  }

  // MARK: Incremental stability

  func testTheCommittedPartNeverChangesAndTheTailIsShort() {
    var samples = circle(radius: 18, count: 500, jitter: 0.02)
    // a corner in the middle of the stroke too
    samples += stream(count: 120, path: { t in Vec2(70 + 40 * t, 50 + 10 * t) }).map { var m = $0; m.time += 10; return m }
    for sharpness in [0.0, 0.35] {
      let s = settings(sharpness: sharpness)
      var b = StrokeBuilder(settings: s)
      var previous: [StrokeNode] = []
      var previousStable = 0
      var longestTail = 0
      for (k, sample) in samples.enumerated() {
        b.append([sample])
        let now = b.nodes()
        // Final nodes are bit for bit what they were.
        XCTAssertEqual(Array(now.prefix(previousStable)), Array(previous.prefix(previousStable)))
        if sharpness == 0 {
          // No taper, no cut: positions never change before the open span (its control and end node, the last two).
          if previous.count >= 3 {
            let keep = previous.count - 2
            XCTAssertEqual(now.prefix(keep).map { $0.x }, previous.prefix(keep).map { $0.x })
            XCTAssertEqual(now.prefix(keep).map { $0.y }, previous.prefix(keep).map { $0.y })
          }
        } else if k % 25 == 0, previous.count >= 9 {
          // With tapers, a span is cut where a taper begins or ends (the head's cut moves with the head), but the
          // curve before the open span is the same curve: every point of it is on the new chain. (The open span is
          // at most three pieces when cut, the last six nodes.)
          let before = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: Array(previous.prefix(previous.count - 6)))
          for seg in before.segments {
            for t in [0.25, 0.5, 0.75] {
              XCTAssertLessThan(closestDistance(from: seg.point(at: t), to: now), 1e-3, "sample \(k)")
            }
          }
        }
        previous = now
        previousStable = b.stableNodeCount
        longestTail = max(longestTail, now.count - b.stableNodeCount)
      }
      XCTAssertGreaterThan(b.stableNodeCount, previous.count / 2, "most of the stroke is final")
      XCTAssertLessThan(longestTail, 40, "the tail is a few spans, not the stroke")
    }
  }

  func testTheLineAtPenUpIsTheLineJustBeforeIt() {
    // `nodes()` is the stroke as if the pen lifted now, so lifting changes nothing; a repeated final sample (the
    // end of a touch repeats the last position) is dropped, too.
    let samples = circle(count: 300)
    var b = StrokeBuilder(settings: settings())
    b.append(samples)
    let before = b.nodes()
    b.append([samples.last!])
    XCTAssertEqual(b.nodes(), before)
  }

  // MARK: Corners, taps, jumps

  func testCornersStaySharp() {
    // A zigzag with 70 degree turns, drawn densely.
    let corners = [Vec2(10, 10), Vec2(40, 20), Vec2(15, 35), Vec2(45, 50)]
    var samples: [PenSample] = []
    var time = 100.0
    for i in 0..<(corners.count - 1) {
      let a = corners[i], c = corners[i + 1]
      let n = Int(simd_length(c - a) / 0.3)
      for k in (i == 0 ? 0 : 1)...n {
        samples.append(PenSample(point: a + (c - a) * (Double(k) / Double(n)), time: time, force: 0.25, hasForce: true))
        time += 1.0 / 240
      }
    }
    let nodes = build(samples, settings(sharpness: 0))
    for corner in corners.dropFirst().dropLast() {
      let nearest = nodes.map { simd_length($0.point - corner) }.min() ?? .infinity
      XCTAssertLessThan(nearest, 0.2, "a node sits on the corner at \(corner)")
    }
    XCTAssertLessThan(nodes.count, samples.count / 10)
    // and the straight parts stay straight: samples within tolerance of the line
    var worst = 0.0
    for s in samples { worst = max(worst, distance(from: s.point, toCentreLineOf: nodes)) }
    XCTAssertLessThan(worst, 0.2)
  }

  func testAHairpinKeepsItsTip() {
    var samples: [PenSample] = []
    for i in 0...80 { samples.append(PenSample(point: Vec2(10 + Double(i) * 0.4, 20), time: 100 + Double(i) / 240, force: 0.25, hasForce: true)) }
    for i in 1...80 { samples.append(PenSample(point: Vec2(42 - Double(i) * 0.4, 20.5), time: 100 + Double(80 + i) / 240, force: 0.25, hasForce: true)) }
    let nodes = build(samples, settings(sharpness: 0))
    XCTAssertLessThan(nodes.map { simd_length($0.point - Vec2(42, 20)) }.min() ?? .infinity, 0.3, "the turning point is a node")
    var worst = 0.0
    for s in samples { worst = max(worst, distance(from: s.point, toCentreLineOf: nodes)) }
    XCTAssertLessThan(worst, 0.25)
  }

  func testATapIsADotSizedByTheStrongestForce() {
    var b = StrokeBuilder(settings: settings(sensitivity: 1, sharpness: 1))
    b.append([
      PenSample(point: Vec2(5, 5), time: 1, force: 0.05, hasForce: true),
      PenSample(point: Vec2(5.01, 5), time: 1.004, force: 0.4, hasForce: true),
      PenSample(point: Vec2(5, 5.01), time: 1.008, force: 0.2, hasForce: true),
    ])
    let nodes = b.nodes()
    XCTAssertEqual(nodes.count, 1)
    XCTAssertTrue(b.isDot)
    let expected = 2.2 / 2 * ForceResponseCurve(sensitivity: 1).widthFactor(PressureInput(force: 0.4, hasForce: true))
    XCTAssertEqual(Double(nodes[0].r), expected, accuracy: 1e-5, "a round dot: no taper")
    XCTAssertEqual(nodes[0].x, 5)
  }

  func testTwoSamplesAreAStraightSegmentAndOneFarJumpIsCutIntoShortSpans() {
    let near = build([PenSample(point: Vec2(0, 0), time: 0), PenSample(point: Vec2(3, 0), time: 0.01)], settings(sharpness: 0))
    XCTAssertEqual(near.count, 3)
    XCTAssertEqual(near[1].x, 1.5, accuracy: 1e-5)
    let far = build([PenSample(point: Vec2(0, 0), time: 0), PenSample(point: Vec2(100, 0), time: 0.05)], settings())
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: far)
    XCTAssertGreaterThanOrEqual(stroke.segmentCount, 4)
    for seg in stroke.segments { XCTAssertLessThanOrEqual(seg.bounds.width, StrokeBuilder.maximumSpanChord + 2 * 2.2) }
  }

  // MARK: Pressure and sharpness

  func testSensitivityZeroIsConstantWidthAndOneIsStrong() {
    let ramp: (Double) -> Double = { 0.05 + 0.5 * $0 }
    let samples = stream(count: 300, force: ramp) { t in Vec2(10 + 60 * t, 30) }
    let flat = build(samples, settings(sensitivity: 0, sharpness: 0))
    XCTAssertTrue(flat.allSatisfy { abs(Double($0.r) - 1.1) < 1e-6 }, "no sensitivity, no taper: every radius is thickness / 2")
    let strong = build(samples, settings(sensitivity: 1, sharpness: 0))
    let radii = strong.enumerated().filter { $0.offset % 2 == 0 }.map { Double($0.element.r) }
    let ends = ForceResponseCurve(sensitivity: 1)
    let expectedRatio = ends.widthFactor(PressureInput(force: 0.55, hasForce: true)) / ends.widthFactor(PressureInput(force: 0.05, hasForce: true))
    XCTAssertEqual(radii.last! / radii.first!, expectedRatio, accuracy: 0.35, "pressing harder makes the line much wider (the ramp 0.05 ... 0.55 spans 0.62x ... 3.4x)")
    XCTAssertGreaterThan(radii.last! / radii.first!, 4.5)
    for (a, b) in zip(radii, radii.dropFirst()) { XCTAssertGreaterThanOrEqual(b, a - 0.02, "and monotonically, as the force ramps up") }
    let half = build(samples, settings(sensitivity: 0.5, sharpness: 0))
    let halfRatio = Double(half.last!.r) / Double(half.first!.r)
    XCTAssertLessThan(halfRatio, radii.last! / radii.first!)
    XCTAssertGreaterThan(halfRatio, 1.5)
  }

  func testTheNeutralForceGivesExactlyTheThickness() {
    let neutral = pow(ForceResponseCurve.neutral, 1 / ForceResponseCurve.easing) * ForceResponseCurve.firmForce
    for sensitivity in [0.0, 0.3, 1.0] {
      XCTAssertEqual(ForceResponseCurve(sensitivity: sensitivity).widthFactor(PressureInput(force: neutral, hasForce: true)), 1, accuracy: 1e-9)
    }
  }

  func testSharpnessTapersBothEndsAndZeroIsBlunt() {
    let samples = stream(count: 400) { t in Vec2(10 + 80 * t, 30) }
    let blunt = build(samples, settings(sensitivity: 0, sharpness: 0))
    XCTAssertEqual(Double(blunt.first!.r), 1.1, accuracy: 1e-6)
    XCTAssertEqual(Double(blunt.last!.r), 1.1, accuracy: 1e-6)
    let sharp = build(samples, settings(sensitivity: 0, sharpness: 1))
    XCTAssertEqual(Double(sharp.first!.r), 1.1 * 0.08, accuracy: 0.01, "a fine point at the start")
    XCTAssertEqual(Double(sharp.last!.r), 1.1 * 0.08, accuracy: 0.01, "and at the end")
    let middle = sharp[sharp.count / 2]
    XCTAssertEqual(Double(middle.r), 1.1, accuracy: 1e-3, "full width between the tapers")
    // The taper is as long as it says: the radius is back to full 2.5 x thickness from the end.
    let taper = TipTaper(sharpness: 1, thickness: 2.2)
    XCTAssertEqual(taper.length, 5.5, accuracy: 1e-9)
    // An end node: a control node's radius is not a radius on the line (it is chosen so the segment passes
    // through the middle sample's radius).
    let at = sharp.enumerated().first { $0.offset % 2 == 0 && $0.element.x >= 10 + Float(taper.length) + 0.5 }!.element
    XCTAssertEqual(Double(at.r), 1.1, accuracy: 0.02)
  }

  func testATaperIsAsLongAsItSaysOnALongStraightSpanAndNeverBulges() {
    // A straight line is one long span; its radius is a quadratic along the segment, so without a cut where the
    // taper ends the start taper was stretched over half the span and bulged past the full width after it.
    let samples = stream(count: 300, force: { _ in 0.25 }) { t in Vec2(5 + 30 * t, 20) }
    for sharpness in [0.35, 1.0] {
      let nodes = build(samples, settings(sensitivity: 0, sharpness: sharpness))
      let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: nodes)
      let taper = TipTaper(sharpness: sharpness, thickness: 2.2)
      var widest = 0.0
      var fullFrom = Double.infinity
      for seg in stroke.segments {
        for k in 0...50 {
          let t = Double(k) / 50
          let r = seg.radius(at: t)
          let x = seg.point(at: t).x - 5
          widest = max(widest, r)
          if r >= 1.1 * 0.98 { fullFrom = min(fullFrom, x) }
        }
      }
      XCTAssertLessThanOrEqual(widest, 1.1 * 1.01, "sharpness \(sharpness): no bulge past the full width")
      XCTAssertLessThan(fullFrom, taper.length * 1.05, "sharpness \(sharpness): full width within the taper's length")
    }
  }

  /// The radius of a chain along a straight horizontal line at page x (inverting the segment's x(t) by bisection).
  func radius(atX x: Double, of nodes: [StrokeNode]) -> Double? {
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: nodes)
    for seg in stroke.segments {
      let x0 = seg.a.point.x, x1 = seg.c.point.x
      guard x >= min(x0, x1) - 1e-9, x <= max(x0, x1) + 1e-9 else { continue }
      var lo = 0.0, hi = 1.0
      for _ in 0..<50 {
        let mid = (lo + hi) / 2
        if (seg.point(at: mid).x < x) == (x1 > x0) { lo = mid } else { hi = mid }
      }
      return seg.radius(at: (lo + hi) / 2)
    }
    return nil
  }

  func testThePressureDetailSurvivesOnALongStraightLine() {
    // A press that wavers every 7 units along a 40-unit straight line. A span may run 24 units, and a quadratic
    // radius over it flattens the waver: the fit now bounds the radius error as it bounds the line's.
    let samples = stream(count: 600, force: { t in 0.25 + 0.2 * sin(t * 40 / 7 * 2 * .pi) }) { t in Vec2(5 + 40 * t, 20) }
    var s = settings(sensitivity: 1, sharpness: 0)
    let bounded = build(samples, s)
    let bound = s.radiusTolerance
    var reference = s
    reference.radiusTolerance = 1e-5
    let exact = build(samples, reference)
    s.radiusTolerance = .infinity
    let unbounded = build(samples, s)

    func worst(_ nodes: [StrokeNode]) -> Double {
      var w = 0.0
      for k in 0...120 {
        let x = 8 + 29.0 * Double(k) / 120
        if let a = radius(atX: x, of: nodes), let b = radius(atX: x, of: exact) { w = max(w, abs(a - b)) }
      }
      return w
    }
    XCTAssertLessThanOrEqual(worst(bounded), 1.6 * bound, "the radius is within the stated bound of the per-sample radius")
    XCTAssertGreaterThan(worst(unbounded), 3 * worst(bounded), "without the bound the waver is flattened (this test bites)")
    XCTAssertGreaterThan(bounded.count, unbounded.count, "the detail costs nodes")
    XCTAssertLessThan(bounded.count, exact.count / 2, "but far fewer than one per sample")
  }

  func testTheRadiusToleranceFollowsTheThicknessWithAFloor() {
    XCTAssertEqual(settings(thickness: 4).radiusTolerance, 0.12, accuracy: 1e-12)
    XCTAssertEqual(settings(thickness: 0.4).radiusTolerance, 0.012, accuracy: 1e-12)
    XCTAssertEqual(StrokeBuilderSettings(thickness: 0.1, taper: TipTaper(sharpness: 0, thickness: 0.1), curve: PressureCurveFactory.make(sensitivity: 0), tolerance: 0.1).radiusTolerance, 0.01, accuracy: 1e-12)
  }

  func testAPressWithALittleMovementIsADotNotASpeck() {
    // A tap is a round dot; the same tap with a few hundredths of a unit of movement must not shrink to the tapered
    // speck a two-taper stroke of no length would be.
    let still = build([PenSample(point: Vec2(5, 5), time: 1, force: 0.25, hasForce: true)], settings(sharpness: 1))
    let moved = build([PenSample(point: Vec2(5, 5), time: 1, force: 0.25, hasForce: true), PenSample(point: Vec2(5.15, 5), time: 1.01, force: 0.25, hasForce: true)], settings(sharpness: 1))
    XCTAssertEqual(still.count, 1)
    XCTAssertGreaterThan(Double(moved.map { $0.r }.max()!), 0.85 * Double(still[0].r))
  }

  func testAFingerThinsWithSpeedAndSensitivityZeroKeepsItConstant() {
    func width(speed: Double, sensitivity: Double) -> Double {
      let n = 200
      let samples = (0..<n).map { i in PenSample(point: Vec2(10 + Double(i) * speed / 240, 30), time: 100 + Double(i) / 240) }
      let nodes = build(samples, settings(sensitivity: sensitivity, sharpness: 0))
      return Double(nodes[nodes.count / 2].r)
    }
    XCTAssertGreaterThan(width(speed: 60, sensitivity: 1), width(speed: 900, sensitivity: 1) * 1.4, "slow is wider than fast")
    XCTAssertEqual(width(speed: 60, sensitivity: 0), width(speed: 900, sensitivity: 0), accuracy: 1e-9)
  }

  func testAHairlineOfPointOneIsBuiltAndItsFitStaysInsideTheLine() {
    let configuration = PenConfiguration(thickness: 0.1, colorPacked: 0, pressureSensitivity: 1, tipSharpness: 1)
    for zoom in [0.5, 1.4, 8.4] {
      let s = StrokeBuilderSettings(configuration: configuration, zoom: zoom)
      XCTAssertLessThanOrEqual(s.tolerance, 0.05 + 1e-12, "the fit error is at most half the line's width")
      XCTAssertGreaterThanOrEqual(s.tolerance, StrokeBuilderSettings.toleranceRange.lowerBound)
      var b = StrokeBuilder(settings: s)
      b.append(circle())
      let nodes = b.nodes()
      XCTAssertGreaterThan(nodes.count, 8)
      XCTAssertTrue(nodes.allSatisfy { $0.r > 0 && Double($0.r) <= 0.05 * 3.4 + 1e-6 }, "radii stay positive and within thickness / 2 x 3.4")
      let taper = configuration.taper
      XCTAssertEqual(taper.length, 0.25, accuracy: 1e-12)
      XCTAssertEqual(Double(nodes.first!.r), 0.05 * taper.tip * s.curve.widthFactor(PressureInput(force: 0, hasForce: false)), accuracy: 0.05 * 3.4)
    }
    // From 0.24 up the cap is the old one.
    let normal = StrokeBuilderSettings(configuration: PenConfiguration(thickness: 2.2, colorPacked: 0, pressureSensitivity: 0.5, tipSharpness: 0.35), zoom: 0.5)
    XCTAssertEqual(normal.tolerance, 0.12)
  }

  func testThicknessIsInPageUnitsWhateverTheZoom() {
    let configuration = PenConfiguration(thickness: 3, colorPacked: 0, pressureSensitivity: 0.5, tipSharpness: 0.35)
    let samples = circle()
    var radii: [[Float]] = []
    for zoom in [1.4, 2.8, 8.4] {
      var b = StrokeBuilder(settings: StrokeBuilderSettings(configuration: configuration, zoom: zoom))
      b.append(samples)
      radii.append(b.nodes().map { $0.r })
    }
    // The fit's tolerance follows the zoom, so node counts differ; the radius at the middle does not.
    for r in radii { XCTAssertEqual(Double(r[r.count / 2]), 1.5 * ForceResponseCurve(sensitivity: 0.5).widthFactor(PressureInput(force: 0.25, hasForce: true)), accuracy: 0.05) }
    XCTAssertLessThan(StrokeBuilderSettings(configuration: configuration, zoom: 8.4).tolerance, StrokeBuilderSettings(configuration: configuration, zoom: 1.4).tolerance)
  }

  // MARK: Late force and prediction

  func testALateForceHoldsTheFreezeUntilItArrivesThenTheStrokeFreezesAgain() {
    var samples = stream(count: 400, force: { _ in 0.25 }) { t in Vec2(10 + 80 * t, 30 + 5 * sin(t * 12)) }
    samples[120].force = 0
    samples[120].estimationIndex = 7
    var b = StrokeBuilder(settings: settings(sensitivity: 1, sharpness: 0))
    b.append(Array(samples[0...120]))
    let stableAtTheEstimate = b.stableNodeCount
    b.append(Array(samples[121...180]))
    // 60 more samples is 0.25 s: still within the timeout, so nothing from sample 120 on is frozen.
    XCTAssertEqual(b.stableNodeCount, stableAtTheEstimate)
    XCTAssertTrue(b.updateForce(estimationIndex: 7, force: 0.5))
    b.append(Array(samples[181...399]))
    XCTAssertGreaterThan(b.stableNodeCount, stableAtTheEstimate, "the stroke freezes once the force is known")
    XCTAssertFalse(b.updateForce(estimationIndex: 7, force: 0.1), "an update for a sample that is frozen or gone is ignored")
    XCTAssertFalse(b.updateForce(estimationIndex: 99, force: 0.1))
  }

  func testALateForceReachesTheNodeItBelongsTo() {
    func build(updating: Bool) -> [StrokeNode] {
      var b = StrokeBuilder(settings: settings(sensitivity: 1, sharpness: 0))
      var samples = stream(count: 8, force: { _ in 0.25 }) { t in Vec2(10 + 10 * t, 30) }
      samples[7].force = 0
      samples[7].estimationIndex = 4
      b.append(samples)
      if updating { XCTAssertTrue(b.updateForce(estimationIndex: 4, force: 0.55)) }
      return b.nodes()
    }
    let estimated = build(updating: false), real = build(updating: true)
    XCTAssertEqual(estimated.count, real.count)
    XCTAssertGreaterThan(real.last!.r, estimated.last!.r * 1.1, "the head is a node, drawn wider once the real force is known")
    XCTAssertEqual(estimated.first, real.first, "and the start of the stroke is not touched")
  }

  func testAnEstimateThatNeverArrivesStopsHoldingTheFreezeAfterTheTimeout() {
    var samples = stream(count: 600, force: { _ in 0.25 }) { t in Vec2(10 + 80 * t, 30 + 5 * sin(t * 12)) }
    samples[50].estimationIndex = 3
    var b = StrokeBuilder(settings: settings(sharpness: 0))
    b.append(Array(samples[0...100]))
    let held = b.stableNodeCount
    b.append(Array(samples[101...599]))
    XCTAssertGreaterThan(b.stableNodeCount, held)
  }

  func testPredictedSamplesMakeAProvisionalTailThatIsNeverKept() {
    let samples = stream(count: 200) { t in Vec2(10 + 60 * t, 30) }
    var b = StrokeBuilder(settings: settings(sharpness: 0))
    b.append(samples)
    let committed = b.nodes()
    let predicted = (1...3).map { i in PenSample(point: Vec2(70 + Double(i) * 1.5, 30), time: 101 + Double(i) * 0.004, force: 0.25, hasForce: true) }
    let withPrediction = b.nodes(adding: predicted)
    XCTAssertGreaterThan(withPrediction.last!.x, committed.last!.x + 3, "the line runs on to the predicted point")
    XCTAssertEqual(b.nodes(), committed, "the builder itself did not change")
    XCTAssertEqual(b.nodes(adding: []), committed)
  }

  func testNothingIsBuiltFromNothingAndOneSampleIsADot() {
    var b = StrokeBuilder(settings: settings())
    XCTAssertEqual(b.nodes(), [])
    XCTAssertTrue(b.isEmpty)
    b.append([PenSample(point: Vec2(1, 2), time: 0)])
    XCTAssertEqual(b.nodes().count, 1)
    XCTAssertEqual(b.nodes(adding: [PenSample(point: Vec2(1, 2), time: 0.1)]).count, 1, "a prediction on the spot adds nothing")
  }
}
