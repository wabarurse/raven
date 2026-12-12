import XCTest
import simd
@testable import InkCore

/// The lasso's geometry: the loop as a mask (winding, self-intersection), the half-length rule, tap picking, the similarity transform
/// of strokes, and the cost of selecting among 10 000 strokes.
final class LassoTests: XCTestCase {
  func node(_ x: Double, _ y: Double, _ r: Double = 1) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  func line(_ store: StrokeStore, from a: Vec2, to b: Vec2, r: Double = 1) -> Stroke {
    Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(a.x, a.y, r), to: node(b.x, b.y, r)))
  }

  func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [Vec2] { [Vec2(x0, y0), Vec2(x1, y0), Vec2(x1, y1), Vec2(x0, y1)] }

  // MARK: The mask

  func testAMaskKnowsInsideFromOutside() {
    let mask = LassoMask(loop: square(100, 100, 300, 250))
    XCTAssertTrue(mask.contains(Vec2(200, 170)))
    XCTAssertTrue(mask.contains(Vec2(105, 105)))
    XCTAssertFalse(mask.contains(Vec2(50, 170)))
    XCTAssertFalse(mask.contains(Vec2(200, 400)))
    XCTAssertFalse(mask.contains(Vec2(310, 170)))
    XCTAssertTrue(LassoMask(loop: [Vec2(1, 1), Vec2(5, 5)]).isEmpty, "two points make no loop")
    XCTAssertFalse(LassoMask(loop: [Vec2(1, 1), Vec2(5, 5)]).contains(Vec2(2, 2)))
  }

  func testASelfIntersectingLoopHoldsBothLobes() {
    // A figure of eight: two lobes wound the opposite way round.
    let eight: [Vec2] = [Vec2(100, 100), Vec2(200, 200), Vec2(300, 100), Vec2(300, 300), Vec2(200, 200), Vec2(100, 300)]
    let mask = LassoMask(loop: eight)
    XCTAssertTrue(mask.contains(Vec2(150, 200)), "the left lobe")
    XCTAssertTrue(mask.contains(Vec2(250, 200)), "the right lobe")
    XCTAssertFalse(mask.contains(Vec2(200, 120)), "the notch above the crossing")
    XCTAssertFalse(mask.contains(Vec2(50, 200)))
  }

  func testALoopDrawnTwiceRoundStillHoldsItsInside() {
    var loop = (0..<24).map { k -> Vec2 in let a = Double(k) / 24 * 2 * .pi; return Vec2(200 + 80 * cos(a), 200 + 80 * sin(a)) }
    loop += loop
    XCTAssertTrue(LassoMask(loop: loop).contains(Vec2(200, 200)), "non-zero winding: round twice is not outside")
  }

  func testTheMaskIsClippedToThePageAndAnyOrientationWorks() {
    let clockwise = LassoMask(loop: square(-50, -50, 100, 100), clip: Rect(x: 0, y: 0, width: 595, height: 842))
    XCTAssertTrue(clockwise.contains(Vec2(10, 10)))
    XCTAssertFalse(clockwise.contains(Vec2(-10, -10)), "outside the page is outside the mask")
    let counter = LassoMask(loop: square(100, 100, 300, 250).reversed())
    XCTAssertTrue(counter.contains(Vec2(200, 170)))
  }

  // MARK: The half-length rule

  func testAStrokeIsSelectedWhenAtLeastHalfItsLengthIsInside() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(595, 842)
    let s = line(store, from: Vec2(100, 100), to: Vec2(300, 100))   // 200 long
    store.append(s, to: page)
    let strokes = store.strokes(on: page)!
    func picked(upTo x: Double) -> Bool { !StrokeSelector.strokes(in: strokes, pageSize: size, mask: LassoMask(loop: square(50, 60, x, 140))).isEmpty }
    XCTAssertFalse(picked(upTo: 190), "45 % inside: not selected")
    XCTAssertTrue(picked(upTo: 210), "55 % inside: selected")
    XCTAssertTrue(picked(upTo: 400), "all of it inside")
    XCTAssertTrue(StrokeSelector.strokes(in: strokes, pageSize: size, mask: LassoMask(loop: square(400, 400, 500, 500))).isEmpty, "a loop elsewhere selects nothing")
  }

  func testDotsAndZeroLengthStrokesAreJudgedByTheirCentre() {
    let store = StrokeStore()
    let page = PageID()
    let dot = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: [node(150, 150, 3)])
    let still = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: [node(400, 400), node(400, 400), node(400, 400)])
    store.append(contentsOf: [dot, still], to: page)
    let strokes = store.strokes(on: page)!
    let picked = StrokeSelector.strokes(in: strokes, pageSize: Vec2(595, 842), mask: LassoMask(loop: square(100, 100, 200, 200)))
    XCTAssertEqual(picked.map { $0.id }, [dot.id])
    let both = StrokeSelector.strokes(in: strokes, pageSize: Vec2(595, 842), mask: LassoMask(loop: square(100, 100, 500, 500)))
    XCTAssertEqual(both.map { $0.id }, [dot.id, still.id], "in z-order")
  }

  func testTheLoopSelectsInZOrderThroughTheGridAndThroughTheFullScanAlike() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(595, 842)
    var rng = SplitMix64(seed: 3)
    let strokes = (0..<400).map { _ in line(store, from: Vec2(rng.uniform(10, 580), rng.uniform(10, 830)), to: Vec2(rng.uniform(10, 580), rng.uniform(10, 830))) }
    store.append(contentsOf: strokes, to: page)
    let list = store.strokes(on: page)!
    for loop in [square(40, 40, 200, 160), square(10, 10, 585, 400), square(0, 0, 595, 842)] {
      let mask = LassoMask(loop: loop)
      let found = StrokeSelector.strokes(in: list, pageSize: size, mask: mask)
      let brute = list.strokes.filter { StrokeSelector.insideShare(of: $0, in: mask) >= StrokeSelector.selectedShare }
      XCTAssertEqual(found.map { $0.id }, brute.map { $0.id })
      XCTAssertEqual(found.map { $0.id }, found.map { $0.id }.sorted(), "ascending ids are ascending z here: bottom first")
    }
  }

  // MARK: The outline: the closed area

  func testAnOpenLoopIsClosedByTheStraightLineBackToItsFirstPointInTheMaskAndInTheOutline() {
    // A "C": three sides of a square, lifted before the fourth. The mask closes it the way the outline does.
    let open = [Vec2(100, 100), Vec2(300, 100), Vec2(300, 300), Vec2(100, 300)]
    let mask = LassoMask(loop: open)
    XCTAssertTrue(mask.contains(Vec2(150, 200)), "the part beside the missing side is in the area")
    XCTAssertTrue(LassoOutline.contains(Vec2(150, 200), in: open))
    XCTAssertFalse(LassoOutline.contains(Vec2(90, 200), in: open), "the closing line is the area's edge")
    XCTAssertFalse(mask.contains(Vec2(90, 200)))
    for p in [Vec2(120, 280), Vec2(280, 120), Vec2(50, 50), Vec2(310, 200), Vec2(200, 99)] {
      XCTAssertEqual(mask.contains(p), LassoOutline.contains(p, in: open), "mask and outline are the same shape at \(p)")
    }
    XCTAssertEqual(LassoOutline.distance(from: Vec2(90, 200), to: open), 10, accuracy: 1e-9, "distance to the closing side")
  }

  func testAFigureOfEightOutlineHoldsBothLobesAndSimplifyingKeepsTheShape() {
    var eight: [Vec2] = []
    for k in 0..<400 {
      let t = Double(k) / 400 * 2 * .pi
      eight.append(Vec2(200 + 100 * sin(t), 200 + 60 * sin(2 * t)))
    }
    let thin = LassoOutline.simplified(eight, tolerance: 0.5)
    XCTAssertLessThan(thin.count, eight.count)
    XCTAssertEqual(thin.first, eight.first)
    XCTAssertEqual(thin.last, eight.last)
    for probe in [Vec2(150, 170), Vec2(250, 230), Vec2(150, 230), Vec2(200, 200), Vec2(500, 500)] {
      XCTAssertEqual(LassoOutline.contains(probe, in: thin), LassoOutline.contains(probe, in: eight), "at \(probe)")
    }
    XCTAssertEqual(LassoOutline.simplified(square(0, 0, 10, 10), tolerance: 1).count, 4, "a rectangle keeps its corners")
    XCTAssertEqual(LassoOutline.bounds(of: thin)!.width, LassoOutline.bounds(of: eight)!.width, accuracy: 0.5)
  }

  // MARK: A tap

  func testATapPicksTheTopmostStrokeUnderIt() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(595, 842)
    let under = line(store, from: Vec2(100, 200), to: Vec2(300, 200), r: 2)
    let over = line(store, from: Vec2(200, 100), to: Vec2(200, 300), r: 2)
    store.append(contentsOf: [under, over], to: page)
    let list = store.strokes(on: page)!
    XCTAssertEqual(StrokeSelector.stroke(at: Vec2(200, 200), reach: 4, in: list, pageSize: size)?.id, over.id, "where they cross the one on top")
    XCTAssertEqual(StrokeSelector.stroke(at: Vec2(150, 203), reach: 4, in: list, pageSize: size)?.id, under.id, "within the reach of the thin line")
    XCTAssertNil(StrokeSelector.stroke(at: Vec2(150, 230), reach: 4, in: list, pageSize: size))
    XCTAssertNil(StrokeSelector.stroke(at: Vec2(10, 10), reach: 4, in: list, pageSize: size))
  }

  // MARK: Handles

  /// A word at the fit (30 x 10 units at zoom 1.4: 42 x 14 points): every corner's 24-point reach covers its middle, so a touch there
  /// resized the word instead of moving it. Inside the box a corner reaches a quarter of the shorter side; outside, its full reach.
  func testATouchInTheMiddleOfASmallSelectionMovesItAndItsCornersStillResize() {
    let camera = Camera(centre: Vec2(100, 100), zoom: 1.4, viewport: Vec2(834, 1210))
    let geometry = SelectionGeometry(base: Rect(x: 85, y: 95, width: 30, height: 10), pageOrigin: .zero)
    let c = geometry.viewCorners(camera)
    let mid = (c[0] + c[2]) / 2
    XCTAssertEqual(geometry.hit(mid, camera: camera), .body, "the middle of a word moves it")
    XCTAssertEqual(geometry.hit(mid + Vec2(15, 0), camera: camera), .body)
    XCTAssertEqual(geometry.hit(c[2] + Vec2(6, 6), camera: camera), .corner(2), "just outside a corner: that corner, full reach")
    XCTAssertEqual(geometry.hit(c[2] + Vec2(-2, -2), camera: camera), .corner(2), "just inside it too")
    XCTAssertEqual(geometry.hit(c[0] + Vec2(-15, -15), camera: camera), .corner(0))
    // A big box is unchanged: 24 points inside a corner still grab it.
    let big = SelectionGeometry(base: Rect(x: 0, y: 0, width: 300, height: 200), pageOrigin: .zero)
    let bc = big.viewCorners(camera)
    XCTAssertEqual(big.hit(bc[2] + Vec2(-15, -15), camera: camera), .corner(2))
    XCTAssertEqual(big.hit((bc[0] + bc[2]) / 2, camera: camera), .body)
  }

  /// The body is the outline, not its bounds: the empty corner of a round selection's box is not the selection's (a loop starts there),
  /// but its corner handles still sit on the bounds.
  func testTheBodyIsTheOutlineAndTheHandlesAreOnItsBounds() {
    let camera = Camera(centre: Vec2(200, 200), zoom: 1.4, viewport: Vec2(834, 1210))
    var circle: [Vec2] = []
    for k in 0..<64 { let t = Double(k) / 64 * 2 * .pi; circle.append(Vec2(200 + 100 * cos(t), 200 + 100 * sin(t))) }
    let geometry = SelectionGeometry(base: Rect(x: 100, y: 100, width: 200, height: 200), pageOrigin: .zero, outline: circle)
    func view(_ p: Vec2) -> Vec2 { camera.viewPoint(fromNotebook: p) }
    XCTAssertEqual(geometry.hit(view(Vec2(200, 200)), camera: camera), .body)
    XCTAssertEqual(geometry.hit(view(Vec2(260, 260)), camera: camera), .body)
    XCTAssertEqual(geometry.hit(view(Vec2(108, 135)), camera: camera), nil, "inside the box, outside the circle")
    XCTAssertEqual(geometry.hit(view(Vec2(100, 100)), camera: camera), .corner(0), "the handle sits on the box's corner")
    XCTAssertEqual(geometry.hit(view(Vec2(300, 300)), camera: camera), .corner(2))
    XCTAssertEqual(geometry.hit(view(Vec2(300, 200)) + Vec2(5, 0), camera: camera), .body, "a few points past the edge still grab (slop)")
    XCTAssertNil(geometry.hit(view(Vec2(300, 200)) + Vec2(20, 0), camera: camera))
    // Turned a quarter about the middle and moved: the same test through the transform.
    var moved = geometry
    moved.transform = Similarity2D.rotation(.pi / 2, about: Vec2(200, 200)).then(.translation(Vec2(40, 0)))
    XCTAssertEqual(moved.hit(view(Vec2(240, 200)), camera: camera), .body)
    XCTAssertNil(moved.hit(view(Vec2(120, 200)), camera: camera), "the circle moved right")
    XCTAssertEqual(moved.viewOutline(camera).count, 64)
  }

  // MARK: The similarity

  func testSimilarityComposesInvertsAndKeepsItsFixedPoint() {
    let t = Similarity2D.about(Vec2(100, 50), scale: 2, angle: 0.3).then(.translation(Vec2(7, -3)))
    let p = Vec2(12, 34)
    let there = t.apply(p)
    let back = t.inverse!.apply(there)
    XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
    XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
    XCTAssertEqual(t.scale, 2, accuracy: 1e-12)
    XCTAssertEqual(t.angle, 0.3, accuracy: 1e-12)
    let pivot = Similarity2D.scale(1.7, about: Vec2(40, 60))
    XCTAssertEqual(pivot.apply(Vec2(40, 60)).x, 40, accuracy: 1e-12)
    XCTAssertEqual(pivot.apply(Vec2(40, 60)).y, 60, accuracy: 1e-12)
    // then(): first this, then that.
    let a = Similarity2D.translation(Vec2(10, 0)), b = Similarity2D.about(.zero, scale: 3)
    XCTAssertEqual(a.then(b).apply(Vec2(1, 1)), Vec2(33, 3))
    XCTAssertNil(Similarity2D(a: 0, b: 0).inverse)
  }

  func testAStrokeIsASimilarityTransformOfItselfRadiusIncluded() {
    let store = StrokeStore()
    var rng = SplitMix64(seed: 8)
    let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x336699), nodes: StrokeChain.smooth((0..<12).map { _ in node(rng.uniform(10, 500), rng.uniform(10, 800), rng.uniform(0.5, 3)) }), group: StrokeID(99))
    let t = Similarity2D.about(Vec2(120, 300), scale: 1.8, angle: -0.7).then(.translation(Vec2(33, 21)))
    let moved = stroke.transformed(by: t)
    XCTAssertEqual(moved.id, stroke.id)
    XCTAssertEqual(moved.color, stroke.color)
    XCTAssertEqual(moved.group, stroke.group)
    for (a, b) in zip(stroke.nodes, moved.nodes) {
      let p = t.apply(a.point)
      XCTAssertEqual(Double(b.x), p.x, accuracy: 1e-3)
      XCTAssertEqual(Double(b.y), p.y, accuracy: 1e-3)
      XCTAssertEqual(Double(b.r), Double(a.r) * 1.8, accuracy: 1e-5, "stroke widths scale with it")
    }
    // The ink is the original's, moved: the distance to the moved ink at the moved point is the original's, times the scale.
    let probe = Vec2(250, 400)
    let before = StrokeGeometry.signedDistance(stroke, to: probe)
    let after = StrokeGeometry.signedDistance(moved, to: t.apply(probe))
    XCTAssertEqual(after, before * 1.8, accuracy: 2e-3 + abs(before) * 1e-4)
    // And back again is the original.
    let home = moved.transformed(by: t.inverse!)
    for (a, b) in zip(stroke.nodes, home.nodes) {
      XCTAssertEqual(a.x, b.x, accuracy: 2e-3)
      XCTAssertEqual(a.r, b.r, accuracy: 1e-4)
    }
    XCTAssertEqual(t.bounds(of: Rect(x: 0, y: 0, width: 10, height: 20)).width, abs(1.8 * (10 * cos(0.7) + 20 * sin(0.7))), accuracy: 1e-9)
  }

  // MARK: 10 000 strokes

  func testSelectingAmong10000StrokesFitsTheBudget() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(595, 842)
    var rng = SplitMix64(seed: 21)
    var strokes: [Stroke] = []
    strokes.reserveCapacity(10_000)
    for _ in 0..<10_000 {
      let x = rng.uniform(20, 560), y = rng.uniform(20, 800)
      var pts: [StrokeNode] = []
      for k in 0..<8 { pts.append(node(x + Double(k) * 3.2, y + 4 * sin(Double(k)), 0.9)) }
      strokes.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.smooth(pts)))
    }
    store.append(contentsOf: strokes, to: page)
    let list = store.strokes(on: page)!
    list.prepareGrid(pageSize: size)   // built at the idle moment in the app
    func timed(_ loop: [Vec2]) -> (ms: Double, count: Int) {
      var best = Double.infinity
      var count = 0
      for _ in 0..<5 {
        let mask0 = ProcessInfo.processInfo.systemUptime
        let mask = LassoMask(loop: loop)
        count = StrokeSelector.strokes(in: list, pageSize: size, mask: mask).count
        best = min(best, (ProcessInfo.processInfo.systemUptime - mask0) * 1000)
      }
      return (best, count)
    }
    let part = timed(square(60, 80, 330, 420))      // a loop round a fifth of the page: through the grid
    let whole = timed(square(0, 0, 595, 842))         // round the page: the full scan
    print("selecting among 10 000 strokes: a fifth of the page \(String(format: "%.2f", part.ms)) ms (\(part.count)), the whole page \(String(format: "%.2f", whole.ms)) ms (\(whole.count))")
    XCTAssertGreaterThan(part.count, 1000)
    XCTAssertEqual(whole.count, 10_000)
    XCTAssertLessThan(part.ms, 4, "budget 4 ms on a Mac")
    XCTAssertLessThan(whole.ms, 4, "budget 4 ms on a Mac")
  }
}
