import XCTest
import simd
@testable import InkCore

/// The eraser's geometry: what it cuts, what is left, and that the left-over ink is the original's exactly.
final class EraserCutterTests: XCTestCase {
  func node(_ x: Double, _ y: Double, _ r: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  func stroke(_ nodes: [StrokeNode], id: UInt64 = 1) -> Stroke { Stroke(id: StrokeID(id), color: InkColor(hex: 0xFFFFFF), nodes: nodes) }

  /// A horizontal line of radius `r` along y = `y` from x0 to x1, one or more segments.
  func line(_ x0: Double, _ x1: Double, y: Double = 0, r: Double = 1, id: UInt64 = 1) -> Stroke {
    stroke(StrokeChain.line(from: node(x0, y, r), to: node(x1, y, r)), id: id)
  }

  func pieces(_ outcome: EraseOutcome) -> [[StrokeNode]] {
    if case .cut(let p) = outcome { return p }
    return []
  }

  func asStrokes(_ chains: [[StrokeNode]]) -> [Stroke] { chains.enumerated().map { stroke($1, id: UInt64(100 + $0)) } }

  func inInk(_ strokes: [Stroke], _ p: Vec2, margin: Double = 0) -> Bool {
    for s in strokes where StrokeGeometry.signedDistance(s, to: p) < -margin { return true }
    return false
  }

  let strict = EraserRules(graze: 0, minimumFragmentLength: 0.4)

  // MARK: Remaining ink = original minus the swept area

  func testTheRemainingInkIsTheOriginalMinusTheSweptAreaWithinTheStatedBounds() {
    var rng = SplitMix64(seed: 17)
    var cases = 0
    for _ in 0..<60 {
      var points: [StrokeNode] = []
      var x = rng.uniform(10, 30), y = rng.uniform(20, 80)
      for _ in 0..<8 {
        points.append(node(x, y, rng.uniform(0.4, 2.6)))
        x += rng.uniform(6, 14)
        y += rng.uniform(-12, 12)
      }
      let original = stroke(StrokeChain.smooth(points))
      let radius = rng.uniform(2, 9)
      let a = Vec2(rng.uniform(20, 80), rng.uniform(10, 90)), b = Vec2(rng.uniform(20, 120), rng.uniform(10, 90))
      let capsule = EraserCapsule(a: a, b: b, radius: radius)
      let outcome = EraserCutter.erase(original, with: [capsule], rules: strict, mode: .precise)
      guard case .cut(let chains) = outcome else { continue }   // untouched or removed: nothing to compare
      cases += 1
      let rest = asStrokes(chains)
      let widest = Double(original.nodes.map { $0.r }.max() ?? 0)
      // The most ink that may go beyond the capsule: one radius of centre line at a cut end (the cap stays outside), plus a
      // dropped sliver (at most 0.4 or half the largest radius of centre line, and its own radius).
      let overErase = 2 * widest + max(0.4, 0.5 * widest) + 0.05
      var leftover = 0, lost = 0
      for iy in stride(from: 0, to: 100, by: 1) {
        for ix in stride(from: 0, to: 140, by: 1) {
          let p = Vec2(Double(ix) + 0.37, Double(iy) + 0.61)
          let d = capsule.distanceToAxis(p)
          if d < radius - 0.02 && inInk(rest, p, margin: 0.01) { leftover += 1 }
          if d > radius + overErase && inInk([original], p, margin: 0.01) && !inInk(rest, p) { lost += 1 }
        }
      }
      XCTAssertEqual(leftover, 0, "case \(cases): ink left inside the eraser")
      XCTAssertEqual(lost, 0, "case \(cases): ink erased more than \(overErase) units outside the eraser")
    }
    XCTAssertGreaterThan(cases, 25, "enough of the random cases cut a stroke")
  }

  // MARK: The pieces are the original's curve

  func testAPieceIsTheOriginalCurveAndRadiusProfileOverItsParameters() {
    // One segment with a radius profile that tapers from a fine point: the cut must keep it exactly.
    let original = stroke([node(0, 0, 0.1), node(30, 20, 1.6), node(60, 0, 2.0)])
    let outcome = EraserCutter.erase(original, with: [EraserCapsule(at: Vec2(30, 10), radius: 4)], rules: strict, mode: .precise)
    let chains = pieces(outcome)
    XCTAssertEqual(chains.count, 2)
    let s = original.segment(0)
    func parameter(of p: Vec2) -> Double {
      var best = 0.0, bestD = Double.infinity
      for i in 0...4000 {
        let t = Double(i) / 4000
        let d = simd_length(s.point(at: t) - p)
        if d < bestD { bestD = d; best = t }
      }
      var lo = max(best - 1.0 / 4000, 0), hi = min(best + 1.0 / 4000, 1)
      for _ in 0..<60 {
        let m1 = lo + (hi - lo) * 0.382, m2 = lo + (hi - lo) * 0.618
        if simd_length(s.point(at: m1) - p) < simd_length(s.point(at: m2) - p) { hi = m2 } else { lo = m1 }
      }
      return 0.5 * (lo + hi)
    }
    XCTAssertEqual(chains[0][0], original.nodes[0], "the piece that holds the stroke's tip keeps its node (and so its taper)")
    XCTAssertEqual(chains[1].last, original.nodes[2])
    let first = QuadraticSegment(a: chains[0][0], b: chains[0][1], c: chains[0][2])
    let second = QuadraticSegment(a: chains[1][0], b: chains[1][1], c: chains[1][2])
    let t1 = parameter(of: first.c.point), t2 = parameter(of: second.a.point)
    XCTAssertLessThan(t1, t2)
    for k in 0...20 {
      let u = Double(k) / 20
      XCTAssertEqual(simd_length(first.point(at: u) - s.point(at: u * t1)), 0, accuracy: 2e-3)
      XCTAssertEqual(first.radius(at: u), s.radius(at: u * t1), accuracy: 2e-4)
      XCTAssertEqual(simd_length(second.point(at: u) - s.point(at: t2 + u * (1 - t2))), 0, accuracy: 2e-3)
      XCTAssertEqual(second.radius(at: u), s.radius(at: t2 + u * (1 - t2)), accuracy: 2e-4)
    }
    // The cut ends are round caps with the original radius there (a blunt end where the taper was cut), tangent to the eraser.
    for end in [first.c, second.a] {
      let outside = simd_length(end.point - Vec2(30, 10)) - 4 - Double(end.r)
      XCTAssertGreaterThanOrEqual(outside, -0.01, "the cap does not reach into the eraser")
      XCTAssertLessThan(outside, 0.02, "and touches it")
    }
  }

  func testWholeSegmentsOfAPieceKeepTheirNodesBitForBit() {
    let original = line(0, 100, r: 1.3)   // 5 segments
    let chains = pieces(EraserCutter.erase(original, with: [EraserCapsule(at: Vec2(55, 0), radius: 3)], rules: strict, mode: .precise))
    XCTAssertEqual(chains.count, 2)
    XCTAssertEqual(Array(chains[0].prefix(chains[0].count - 3)), Array(original.nodes.prefix(chains[0].count - 3)), "segments before the cut segment")
    XCTAssertEqual(Array(chains[1].suffix(chains[1].count - 3)), Array(original.nodes.suffix(chains[1].count - 3)), "and after it")
  }

  func testNoPieceIsDegenerateOrZeroLength() {
    var rng = SplitMix64(seed: 4)
    var seen = 0
    for _ in 0..<200 {
      var points: [StrokeNode] = []
      var x = rng.uniform(0, 20)
      for _ in 0..<6 { points.append(node(x, rng.uniform(0, 40), rng.uniform(0.3, 2))); x += rng.uniform(1, 12) }
      let original = stroke(StrokeChain.smooth(points))
      let capsules = (0..<3).map { _ in EraserCapsule(a: Vec2(rng.uniform(0, 60), rng.uniform(0, 40)), b: Vec2(rng.uniform(0, 60), rng.uniform(0, 40)), radius: rng.uniform(1.5, 6)) }
      for chain in pieces(EraserCutter.erase(original, with: capsules, rules: EraserRules(graze: 0.1), mode: .precise)) {
        seen += 1
        XCTAssertGreaterThanOrEqual(chain.count, 3)
        XCTAssertEqual(chain.count % 2, 1, "a chain is end, control, end, ...")
        XCTAssertTrue(chain.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.r.isFinite && $0.r >= 0 })
        XCTAssertTrue(EraserCutter.keepable(chain, rules: EraserRules(graze: 0.1)), "no sliver survives")
        let first = chain[0].point, last = chain[chain.count - 1].point
        let widest = Double(chain.map { $0.r }.max() ?? 0)
        // zero length would be a first and last node on top of each other with nothing between
        XCTAssertTrue(simd_length(last - first) > 1e-4 || chain.count > 3 || widest > 0, "not a point")
      }
    }
    XCTAssertGreaterThan(seen, 100)
  }

  // MARK: Tap, sweep, graze, mode

  func testATapCutsOutExactlyTheDiscUnderIt() {
    let original = line(0, 100, r: 1)
    let chains = pieces(EraserCutter.erase(original, with: [EraserCapsule(at: Vec2(50, 0), radius: 5)], rules: strict, mode: .precise))
    XCTAssertEqual(chains.count, 2)
    // The centre line is erased where it is within R + r = 6 of the tap; the pieces end there.
    XCTAssertEqual(Double(chains[0].last!.x), 44, accuracy: 0.01)
    XCTAssertEqual(Double(chains[1].first!.x), 56, accuracy: 0.01)
  }

  func testAFastSweepBetweenTwoSamplesLeavesNoGap() {
    // Vertical strokes every 20 units; the eraser went from x = 0 to x = 100 in one step (one capsule, not two discs).
    let strokes = (0..<5).map { i in stroke(StrokeChain.line(from: node(10 + Double(i) * 20, -30, 1), to: node(10 + Double(i) * 20, 30, 1)), id: UInt64(i + 1)) }
    let capsule = EraserCapsule(a: Vec2(0, 0), b: Vec2(100, 0), radius: 2)
    for s in strokes {
      XCTAssertEqual(pieces(EraserCutter.erase(s, with: [capsule], rules: strict, mode: .precise)).count, 2, "stroke \(s.id.raw) is cut where the sweep crossed it")
    }
    // Two discs at the ends of the same move would have missed every one of them.
    for s in strokes.dropFirst().dropLast() {
      let discs = [EraserCapsule(at: Vec2(0, 0), radius: 2), EraserCapsule(at: Vec2(100, 0), radius: 2)]
      XCTAssertEqual(EraserCutter.erase(s, with: discs, rules: strict, mode: .precise), .untouched)
    }
  }

  func testAGrazeIsLeftAloneAndADeeperTouchCuts() {
    let original = line(0, 100, r: 1)
    let rules = EraserRules(graze: 0.2)
    // The eraser (radius 5) centred 5.9 above the line reaches the ink's edge by 5 + 1 - 5.9 = 0.1 units: a graze.
    XCTAssertEqual(EraserCutter.erase(original, with: [EraserCapsule(at: Vec2(50, 5.9), radius: 5)], rules: rules, mode: .precise), .untouched)
    // 0.5 deep: cut.
    XCTAssertEqual(pieces(EraserCutter.erase(original, with: [EraserCapsule(at: Vec2(50, 5.5), radius: 5)], rules: rules, mode: .precise)).count, 2)
    // The same graze with a smaller rule is a cut: the rule is the only difference.
    XCTAssertEqual(pieces(EraserCutter.erase(original, with: [EraserCapsule(at: Vec2(50, 5.9), radius: 5)], rules: EraserRules(graze: 0.05), mode: .precise)).count, 2)
    XCTAssertEqual(EraserRules.rules(zoom: 1.4).graze, 0.4 / 1.4, accuracy: 1e-12)
    XCTAssertEqual(EraserRules.rules(zoom: 8).graze, 0.05, accuracy: 1e-12)
    XCTAssertEqual(EraserRules.rules(zoom: 0.2).graze, 0.3, accuracy: 1e-12, "clamped")
  }

  func testStrokeModeRemovesAStrokeItTouchesAndLeavesOtherStrokes() {
    let touched = line(0, 100, r: 1)
    let apart = line(0, 100, y: 30, r: 1)
    let capsule = EraserCapsule(at: Vec2(50, 3), radius: 5)
    XCTAssertEqual(EraserCutter.erase(touched, with: [capsule], rules: EraserRules(graze: 0.1), mode: .stroke), .removed)
    XCTAssertEqual(EraserCutter.erase(apart, with: [capsule], rules: EraserRules(graze: 0.1), mode: .stroke), .untouched)
    // Inflated by the stroke's radius: a thick stroke whose centre line is 7 away is touched by a radius-5 eraser (5 + 3 > 7).
    let thick = line(0, 100, y: 7, r: 3)
    XCTAssertEqual(EraserCutter.erase(thick, with: [EraserCapsule(at: Vec2(50, 0), radius: 5)], rules: EraserRules(graze: 0.1), mode: .stroke), .removed)
  }

  func testASliverAtTheRingsEdgeIsDropped() {
    let original = line(0, 20, r: 1)
    // The eraser takes everything from x = 0.3 on: 0.3 units of the stroke's start are left, under the minimum.
    let outcome = EraserCutter.erase(original, with: [EraserCapsule(at: Vec2(6.3, 0), radius: 5)], rules: strict, mode: .precise)
    XCTAssertEqual(pieces(outcome).count, 1, "the sliver is dropped and the long piece kept")
    XCTAssertEqual(EraserCutter.erase(original, with: [EraserCapsule(a: Vec2(-10, 0), b: Vec2(40, 0), radius: 5)], rules: strict, mode: .precise), .removed, "nothing left at all")
  }

  func testADotIsACircleAndAStrokeOfTwoNodesDrawsNothingSoItIsNeverTouched() {
    let dot = stroke([node(10, 10, 2)])
    XCTAssertEqual(EraserCutter.erase(dot, with: [EraserCapsule(at: Vec2(14, 10), radius: 3)], rules: EraserRules(graze: 0.1), mode: .precise), .removed)
    XCTAssertEqual(EraserCutter.erase(dot, with: [EraserCapsule(at: Vec2(20, 10), radius: 3)], rules: EraserRules(graze: 0.1), mode: .precise), .untouched)
    XCTAssertEqual(EraserCutter.erase(stroke([node(0, 0, 1), node(5, 0, 1)]), with: [EraserCapsule(at: Vec2(2, 0), radius: 5)], rules: strict, mode: .precise), .untouched)
  }

  func testSeveralCapsulesCutOneStrokeOnceWithTheSpansMerged() {
    let original = line(0, 100, r: 1)
    // Two overlapping discs make one gap; a third far away makes another.
    let capsules = [EraserCapsule(at: Vec2(30, 0), radius: 4), EraserCapsule(at: Vec2(36, 0), radius: 4), EraserCapsule(at: Vec2(80, 0), radius: 3)]
    let chains = pieces(EraserCutter.erase(original, with: capsules, rules: strict, mode: .precise))
    XCTAssertEqual(chains.count, 3)
    XCTAssertEqual(Double(chains[0].last!.x), 25, accuracy: 0.01)
    XCTAssertEqual(Double(chains[1].first!.x), 41, accuracy: 0.01)
  }
}
