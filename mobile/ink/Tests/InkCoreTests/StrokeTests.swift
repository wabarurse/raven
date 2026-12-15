import XCTest
import simd
@testable import InkCore

final class StrokeTests: XCTestCase {
  func node(_ x: Double, _ y: Double, _ r: Double = 1) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  func testSmoothChainHasTwoNodesPerSegmentAndSharedEnds() {
    let pts = (0..<8).map { node(Double($0) * 5, sin(Double($0)) * 4) }
    let nodes = StrokeChain.smooth(pts)
    XCTAssertEqual(nodes.count, 2 * (pts.count - 2) + 1)
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0xFFFFFF), nodes: nodes)
    XCTAssertEqual(stroke.segmentCount, pts.count - 2)
    XCTAssertEqual(stroke.segment(0).a, pts[0])
    XCTAssertEqual(stroke.segment(stroke.segmentCount - 1).c, pts.last)
    // Neighbours share their end node and meet with the same tangent (C1).
    for i in 0..<(stroke.segmentCount - 1) {
      let s = stroke.segment(i), n = stroke.segment(i + 1)
      XCTAssertEqual(s.c, n.a)
      let incoming = s.c.point - s.b.point, outgoing = n.b.point - n.a.point
      XCTAssertEqual(incoming.x * outgoing.y - incoming.y * outgoing.x, 0, accuracy: 1e-4)
    }
  }

  func testDotsAndShortChains() {
    XCTAssertEqual(StrokeChain.smooth([]).count, 0)
    let dot = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: StrokeChain.smooth([node(3, 4)]))
    XCTAssertTrue(dot.isDot)
    XCTAssertEqual(dot.segmentCount, 1)
    XCTAssertEqual(dot.segment(0), QuadraticSegment(dot: node(3, 4)))
    let two = StrokeChain.smooth([node(0, 0), node(10, 0)])
    XCTAssertEqual(Stroke(id: StrokeID(2), color: InkColor(hex: 0), nodes: two).segmentCount, 1)
    // A trailing control node without its end is not a segment yet (a stroke being drawn).
    XCTAssertEqual(Stroke(id: StrokeID(3), color: InkColor(hex: 0), nodes: two + [node(12, 1)]).segmentCount, 1)
  }

  func testLinesAreCutIntoShortSegments() {
    let nodes = StrokeChain.line(from: node(0, 0, 0.5), to: node(440, 0, 2))
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: nodes)
    XCTAssertGreaterThanOrEqual(stroke.segmentCount, Int(440 / StrokeChain.maximumSegmentLength))
    for s in stroke.segments { XCTAssertLessThanOrEqual(hypot(s.c.x - s.a.x, s.c.y - s.a.y), Float(StrokeChain.maximumSegmentLength) + 1e-3) }
    XCTAssertEqual(stroke.segment(0).a.r, 0.5)
    XCTAssertEqual(stroke.segment(stroke.segmentCount - 1).c.r, 2, accuracy: 1e-5)
  }

  func testSegmentBoundsContainTheWholeSweep() {
    var rng = SplitMix64(seed: 7)
    for _ in 0..<200 {
      func n() -> StrokeNode { node(rng.uniform(-50, 50), rng.uniform(-50, 50), rng.uniform(0.2, 5)) }
      let seg = QuadraticSegment(a: n(), b: n(), c: n())
      let box = seg.bounds
      for i in 0...40 {
        let t = Double(i) / 40
        let p = seg.point(at: t), r = seg.radius(at: t)
        XCTAssertGreaterThanOrEqual(p.x - r, box.minX - 1e-9)
        XCTAssertLessThanOrEqual(p.x + r, box.maxX + 1e-9)
        XCTAssertGreaterThanOrEqual(p.y - r, box.minY - 1e-9)
        XCTAssertLessThanOrEqual(p.y + r, box.maxY + 1e-9)
      }
    }
  }

  /// The closed-form-plus-bisection distance against a dense sampling of the curve, for straight,
  /// gently curved and tightly curved segments, with constant and changing radius.
  func testSignedDistanceMatchesBruteForce() {
    var rng = SplitMix64(seed: 99)
    for round in 0..<120 {
      let straight = round % 4 == 0
      let a = node(rng.uniform(0, 20), rng.uniform(0, 20), rng.uniform(0.3, 1.5))
      let c = node(a.point.x + rng.uniform(-14, 14), a.point.y + rng.uniform(-14, 14), rng.uniform(0.3, 1.5))
      let mid = StrokeChain.midpoint(a, c)
      let bend = straight ? 0 : rng.uniform(-9, 9)
      let b = StrokeNode(x: mid.x + Float(bend), y: mid.y - Float(bend * 0.7), r: Float(rng.uniform(0.3, 1.5)))
      let seg = QuadraticSegment(a: a, b: b, c: c)
      for _ in 0..<40 {
        let p = Vec2(rng.uniform(-10, 35), rng.uniform(-10, 35))
        var best = Double.infinity
        for i in 0...4000 {
          let t = Double(i) / 4000
          best = min(best, simd_length(seg.point(at: t) - p) - seg.radius(at: t))
        }
        let d = StrokeGeometry.signedDistance(seg, to: p)
        // Every candidate is a real circle of the sweep, so the result is never below the true
        // distance (up to the sampling step), and it is exact where coverage is decided: on the edge.
        XCTAssertGreaterThanOrEqual(d, best - 2e-3, "never less than the sampled minimum")
        if best < 0 { XCTAssertLessThan(d, 0, "inside stays inside, round \(round) at \(p)") }
        if abs(best) < 0.1 { XCTAssertEqual(d, best, accuracy: 2e-3, "round \(round) at \(p)") }
      }
    }
  }

  func testADotIsACircleAndCapsAreRound() {
    let dot = QuadraticSegment(dot: node(5, 5, 2))
    XCTAssertEqual(StrokeGeometry.signedDistance(dot, to: Vec2(5, 5)), -2, accuracy: 1e-9)
    XCTAssertEqual(StrokeGeometry.signedDistance(dot, to: Vec2(9, 5)), 2, accuracy: 1e-9)
    let line = QuadraticSegment(a: node(0, 0, 1), b: node(5, 0, 1), c: node(10, 0, 1))
    XCTAssertEqual(StrokeGeometry.signedDistance(line, to: Vec2(5, 3)), 2, accuracy: 1e-6)
    XCTAssertEqual(StrokeGeometry.signedDistance(line, to: Vec2(-3, 0)), 2, accuracy: 1e-6, "round cap past the start")
    XCTAssertEqual(StrokeGeometry.signedDistance(line, to: Vec2(5, 0)), -1, accuracy: 1e-6)
  }

  func testCoverageIsAOnePixelRamp() {
    XCTAssertEqual(StrokeGeometry.coverage(distance: 0, pixelsPerUnit: 2), 0.5)
    XCTAssertEqual(StrokeGeometry.coverage(distance: -1, pixelsPerUnit: 2), 1)
    XCTAssertEqual(StrokeGeometry.coverage(distance: 1, pixelsPerUnit: 2), 0)
    XCTAssertEqual(StrokeGeometry.coverage(distance: 0.25, pixelsPerUnit: 2), 0)
    XCTAssertEqual(StrokeGeometry.coverage(distance: -0.125, pixelsPerUnit: 2), 0.75, accuracy: 1e-12)
  }

  /// The union of a stroke's segments is the largest coverage of any of them, at every pixel, however
  /// many overlap there: this is the CPU reference the shader's per-stroke union is tested against.
  func testStrokeCoverageIsTheLargestSegmentCoverage() {
    var points: [StrokeNode] = []
    for k in 0..<12 { points.append(node(Double(k) * 6, 8 * sin(Double(k) * 0.7), 1.2 + 0.3 * sin(Double(k)))) }
    let stroke = Stroke(id: StrokeID(1), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.smooth(points))
    var rng = SplitMix64(seed: 5)
    let pxPerUnit = 6.0
    for _ in 0..<400 {
      let p = Vec2(rng.uniform(-3, 70), rng.uniform(-14, 14))
      var best = 0.0
      for i in 0..<stroke.segmentCount {
        best = max(best, StrokeGeometry.coverage(distance: StrokeGeometry.signedDistance(stroke.segment(i), to: p), pixelsPerUnit: pxPerUnit))
      }
      XCTAssertEqual(StrokeGeometry.coverage(of: stroke, at: p, pixelsPerUnit: pxPerUnit), best, accuracy: 1e-12)
      XCTAssertEqual(
        StrokeGeometry.coverage(of: stroke, at: p, pixelsPerUnit: pxPerUnit),
        StrokeGeometry.coverage(distance: StrokeGeometry.signedDistance(stroke, to: p), pixelsPerUnit: pxPerUnit), accuracy: 1e-12)
    }
  }

  /// Dense nodes do not make ink bolder: a chain of nodes 0.2 r apart covers exactly what the
  /// same path with a few nodes covers (the union does not depend on how many pieces it is cut into).
  func testCoverageDoesNotDependOnHowFinelyAStraightStrokeIsCut() {
    let few = Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: StrokeChain.line(from: node(0, 0, 1), to: node(20, 0, 1)))
    var dense: [StrokeNode] = [node(0, 0, 1)]
    for k in 0..<100 {
      dense.append(node((Double(k) + 0.5) * 0.2, 0, 1))
      dense.append(node(Double(k + 1) * 0.2, 0, 1))
    }
    let many = Stroke(id: StrokeID(2), color: InkColor(hex: 0), nodes: dense)
    for y in stride(from: -1.4, through: 1.4, by: 0.07) {
      for x in stride(from: -1.0, through: 21.0, by: 0.9) {
        let p = Vec2(x, y)
        XCTAssertEqual(
          StrokeGeometry.coverage(of: few, at: p, pixelsPerUnit: 2), StrokeGeometry.coverage(of: many, at: p, pixelsPerUnit: 2), accuracy: 1e-6)
      }
    }
  }
}
