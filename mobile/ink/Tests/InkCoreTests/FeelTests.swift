import XCTest
import simd
@testable import InkCore

/// The "snappy and sharp" round (owner, 2026-12-10: "the pages feel too jiggly"): how long every
/// spring takes and that none overshoots, how firm the rubber band is, and that a pinch never
/// slides the page after the fact. Everything is simulated at 120 Hz on a fake clock.
final class SpringFeelTests: XCTestCase {
  /// Seconds until a spring from rest `distance` away is within `tolerance` of its target.
  func settleTime(omega: Double, distance: Double, tolerance: Double) -> Double {
    var x = distance, v = 0.0, t = 0.0
    while abs(x) > tolerance && t < 5 {
      let r = Spring.advance(offset: x, velocity: v, dt: 1.0 / 120, omega: omega)
      XCTAssertGreaterThanOrEqual(r.offset, 0, "a critically damped spring from rest never crosses its target")
      XCTAssertLessThanOrEqual(r.offset, x + 1e-12, "and only ever approaches it")
      x = r.offset; v = r.velocity; t += 1.0 / 120
    }
    return t
  }

  func testSpringBackSettlesInAboutAQuarterSecond() {
    XCTAssertEqual(Spring.omega, 30)
    // To within half a point (one pixel at 2x).
    XCTAssertLessThan(settleTime(omega: Spring.omega, distance: 100, tolerance: 0.5), 0.27)
    XCTAssertLessThan(settleTime(omega: Spring.omega, distance: 300, tolerance: 0.5), 0.31)
    // And to the 0.1 pt where the controller snaps onto the target: no visible tail.
    XCTAssertLessThan(settleTime(omega: Spring.omega, distance: 100, tolerance: MovementTuning.restDistance), 0.33)
    XCTAssertLessThan(settleTime(omega: Spring.omega, distance: 300, tolerance: MovementTuning.restDistance), 0.37)
    // The step 1 spring, for the record: twice as long.
    XCTAssertGreaterThan(settleTime(omega: 14, distance: 100, tolerance: 0.5), 0.5)
  }

  func testGlideSettlesInUnderHalfASecondOverAWholePage() {
    XCTAssertEqual(MovementTuning.glideOmega, 26)
    XCTAssertLessThan(settleTime(omega: MovementTuning.glideOmega, distance: 1000, tolerance: 0.5), 0.42)
  }

  func testNoOvershootEvenWhenReleasedMovingAwayFromTheTarget() {
    // A flick that carries the page past an edge: the spring takes over at 3000 pt/s, 0 pt in.
    // It goes out and comes back once, and never crosses to the other side.
    var x = 0.0, v = 3000.0, peak = 0.0
    for _ in 0..<120 {
      let r = Spring.advance(offset: x, velocity: v, dt: 1.0 / 120)
      x = r.offset; v = r.velocity
      peak = max(peak, x)
      XCTAssertGreaterThanOrEqual(x, -1e-9)
    }
    XCTAssertEqual(peak, 3000 / (Spring.omega * M_E), accuracy: 1.0, "the farthest it goes is v / (w e): 37 pt (was 79)")
    XCTAssertLessThan(x, 0.01)
  }

  func testRubberBandShownDistanceAtFixedFingerDistances() {
    // An 1194 pt axis: the band shows at most 0.3 of it, 358.2 pt.
    let limit = MovementTuning.bandTravel(extent: 1194)
    XCTAssertEqual(limit, 358.2, accuracy: 1e-9)
    XCTAssertEqual(RubberBand.displayed(100, limit: limit), 36.0, accuracy: 0.1)
    XCTAssertEqual(RubberBand.displayed(300, limit: limit), 89.9, accuracy: 0.1)
    XCTAssertEqual(RubberBand.displayed(600, limit: limit), 143.7, accuracy: 0.1)
    XCTAssertLessThan(RubberBand.displayed(100_000, limit: limit), limit)
    // Step 1's band (slope 0.55, travel up to the viewport) showed 53 / 145 / 259 pt for the same fingers.
    XCTAssertEqual(RubberBand.displayed(100, limit: 1194, stiffness: 0.55), 52.6, accuracy: 0.2)
    XCTAssertEqual(RubberBand.displayed(300, limit: 1194, stiffness: 0.55), 145.0, accuracy: 0.2)
    XCTAssertEqual(RubberBand.displayed(600, limit: 1194, stiffness: 0.55), 258.5, accuracy: 0.2)
    // A pull to add a page is measured in finger travel: 200 pt (step 1 armed at 198), which the
    // firmer band shows as 65 pt past the end on this axis (a 100 pt threshold would need 347 pt).
    XCTAssertEqual(MovementTuning.pullThreshold(viewportHeight: 1194), 65.4, accuracy: 0.1)
    XCTAssertEqual(RubberBand.finger(forDisplayed: MovementTuning.pullThreshold(viewportHeight: 1194), limit: limit), 200, accuracy: 1e-6)
    XCTAssertEqual(MovementTuning.pullThreshold(viewportHeight: 874), 61.3, accuracy: 0.1)
    // A short screen keeps the pull reachable.
    XCTAssertEqual(MovementTuning.bandTravel(extent: 393), MovementTuning.rubberBandMinimumTravel)
  }

  func testZoomBandIsFirmerAndShorter() {
    XCTAssertEqual(MovementController.zoomBandLimit, log(1.6), accuracy: 1e-12)
    let shown = RubberBand.displayed(log(3.0), limit: MovementController.zoomBandLimit, stiffness: MovementTuning.zoomBandStiffness)
    XCTAssertLessThan(exp(shown), 1.6)
    XCTAssertEqual(exp(shown), 1.255, accuracy: 0.01, "a pinch to 3x past a limit shows 1.25x (was 1.48x)")
  }
}

extension MovementTests {
  /// Steps at 120 Hz until idle, recording `probe` after every step; returns the seconds taken.
  func trace(_ c: MovementController, seconds: Double = 5, _ probe: () -> Double) -> (elapsed: Double, samples: [Double]) {
    var samples = [probe()]
    var elapsed = 0.0
    c.step(at: clock)
    while c.isAnimating && elapsed < seconds {
      clock += 1.0 / 120; elapsed += 1.0 / 120
      c.step(at: clock)
      samples.append(probe())
    }
    return (elapsed, samples)
  }

  func testEdgeSpringBackIsQuickMonotoneAndLeavesNoTail() {
    let c = makeController()
    drag(c, from: Vec2(400, 300), to: Vec2(400, 700))   // 400 pt past the top: shows about 90 pt
    let top = c.limits.centreRange(axis: 1, zoom: c.camera.zoom).lower
    let shown = (top - c.camera.centre.y) * c.camera.zoom
    XCTAssertEqual(shown, RubberBand.displayed(400, limit: MovementTuning.bandTravel(extent: 1194)), accuracy: 0.01)
    let t = trace(c) { (top - c.camera.centre.y) * c.camera.zoom }
    XCTAssertLessThan(t.elapsed, 0.35, "back at the edge in a third of a second (was 0.76 s)")
    for (a, b) in zip(t.samples, t.samples.dropFirst()) { XCTAssertLessThanOrEqual(b, a + 1e-9, "never moves away from the edge") }
    XCTAssertGreaterThanOrEqual(t.samples.min() ?? 0, -1e-9, "and never past it")
    XCTAssertEqual(c.camera.centre.y, top, accuracy: 1e-12, "lands exactly on the edge")
    XCTAssertEqual(c.phase, .idle)
  }

  func testBelowFitSnapToTheMiddleIsQuickAndMonotone() {
    let c = makeController()
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom, viewport: viewport))
    pinch(c, from: Vec2(600, 500), to: Vec2(600, 500), spread: 200, to: 80)
    XCTAssertLessThan(c.camera.zoom, c.limits.fitZoom)
    let t = trace(c) { c.camera.zoom }
    XCTAssertLessThan(t.elapsed, 0.45, "snaps back to the fit in under half a second (was 0.8 s)")
    for (a, b) in zip(t.samples, t.samples.dropFirst()) { XCTAssertGreaterThanOrEqual(b, a - 1e-12, "zoom only ever rises to the fit") }
    XCTAssertLessThanOrEqual(t.samples.max() ?? 0, c.limits.fitZoom + 1e-12)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-9)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
  }

  func testZoomBounceFromPastTheMaximumIsQuickAndMonotone() {
    let c = makeController()
    pinch(c, from: Vec2(417, 600), to: Vec2(417, 600), spread: 50, to: 50 * (c.limits.maxZoom / c.limits.fitZoom) * 2)
    XCTAssertGreaterThan(c.camera.zoom, c.limits.maxZoom)
    let t = trace(c) { c.camera.zoom }
    XCTAssertLessThan(t.elapsed, 0.45)
    for (a, b) in zip(t.samples, t.samples.dropFirst()) { XCTAssertLessThanOrEqual(b, a + 1e-12) }
    XCTAssertGreaterThanOrEqual(t.samples.min() ?? 0, c.limits.maxZoom - 1e-9, "never below the maximum")
    XCTAssertEqual(c.camera.zoom, c.limits.maxZoom, accuracy: 1e-12)
  }

  func testPullToAddPageGlideLandsQuickly() {
    let doc = Document(pageCount: 3)
    let session = NotebookSession(document: doc, viewport: viewport)
    let c = session.movement
    c.jump(to: c.limits.bottomCamera)
    clock = 0
    drag(c, from: Vec2(400, 900), to: Vec2(400, 380), duration: 0.5, rest: 0.2)
    XCTAssertEqual(doc.pages.count, 4)
    let t = trace(c) { c.camera.centre.y }
    XCTAssertLessThan(t.elapsed, 0.5, "the glide to the new page and the spring-back together: half a second")
    XCTAssertEqual(c.phase, .idle)
  }

  // MARK: Pinch

  /// The page point under the fingers when a pinch starts, off-centre in x (view x 500 of 834).
  private func pinchSetup() -> (c: MovementController, focus: Vec2, point: Vec2) {
    let c = makeController()
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom, viewport: viewport))
    let focus = Vec2(500, 500)   // 83 pt right of the screen's middle
    return (c, focus, c.camera.notebookPoint(fromView: focus))
  }

  /// Zoom path of a pinch from below the fit (0.7 of it) to 3x, in `steps` samples, as spreads.
  private func spreads(steps: Int) -> [Double] {
    // The first sample (spread 100) is the fit; down to 0.7, then up to 3.
    var out: [Double] = []
    for i in 0...steps {
      let f = Double(i) / Double(steps)
      let ratio = f < 0.15 ? 1 - 0.3 * (f / 0.15) : 0.7 * pow(3 / 0.7, (f - 0.15) / 0.85)
      out.append(100 * ratio)
    }
    return out
  }

  func testPinchKeepsThePointUnderTheFingersThroughoutAndNeverSlides() {
    let (c, focus, point) = pinchSetup()
    let steps = 240
    var previousX = c.camera.centre.x
    var largestStep = 0.0, largestErrorStep = 0.0, previousError = 0.0
    var exactFrames = 0
    for (i, spread) in spreads(steps: steps).enumerated() {
      c.touchesChanged(TouchSample(centroid: focus, spread: spread, count: 2), at: Double(i) / 120)
      let seen = c.camera.viewPoint(fromNotebook: point)
      // Down the page the range is wide: the point is under the fingers at every zoom.
      XCTAssertEqual(seen.y, focus.y, accuracy: 1e-6, "y at sample \(i), zoom \(c.camera.zoom / c.limits.fitZoom)")
      // Across: wherever the camera is free (not held at an edge of its range), the point is exact too.
      let range = c.limits.centreRange(axis: 0, zoom: c.camera.zoom)
      if c.camera.centre.x > range.lower + 1e-9 && c.camera.centre.x < range.upper - 1e-9 {
        XCTAssertEqual(seen.x, focus.x, accuracy: 1e-6, "x at sample \(i)")
        exactFrames += 1
      }
      largestStep = max(largestStep, abs(c.camera.centre.x - previousX))
      largestErrorStep = max(largestErrorStep, abs((seen.x - focus.x) - previousError))
      previousX = c.camera.centre.x
      previousError = seen.x - focus.x
    }
    XCTAssertGreaterThan(exactFrames, steps / 4, "the point is exact for the whole free part of the pinch")
    // While the page is narrower than the screen (and just after) it is held centred, then pinned to
    // the screen edge: the page point drifts from the fingers by up to 44 pt for this 83 pt off-centre
    // pinch, but as a smooth function of zoom: no step like the old catch-up (up to 32 pt at once).
    XCTAssertLessThan(largestErrorStep, 4.0, "the drift never jumps (largest step \(largestErrorStep) pt)")
    // From 3x on it is exact at the end.
    let final = c.camera.viewPoint(fromNotebook: point)
    XCTAssertEqual(final.x, focus.x, accuracy: 1e-6)
    XCTAssertEqual(c.camera.zoom / c.limits.fitZoom, 3, accuracy: 1e-9)
    XCTAssertLessThan(largestStep, 4.0, "the centre never jumps (largest step \(largestStep) units)")
  }

  func testPinchIsAPureFunctionOfTheFingers() {
    // Out to 3x and back: the camera is where it started, to the last digit (nothing remembered).
    let (c, focus, _) = pinchSetup()
    let start = c.camera
    let out = spreads(steps: 100).dropFirst(15)
    for (i, spread) in ([100.0] + out).enumerated() { c.touchesChanged(TouchSample(centroid: focus, spread: spread, count: 2), at: Double(i) / 120) }
    for (i, spread) in out.reversed().enumerated() { c.touchesChanged(TouchSample(centroid: focus, spread: spread, count: 2), at: 1 + Double(i) / 120) }
    c.touchesChanged(TouchSample(centroid: focus, spread: 100, count: 2), at: 2)
    XCTAssertEqual(c.camera.zoom, start.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, start.centre.x, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, start.centre.y, accuracy: 1e-9)
  }

  func testNothingMovesAfterTheLastFingerLiftsInsideTheLimits() {
    // Pinched off-centre while the page is narrower than the screen: the page is already centred
    // (hard, as a function of zoom), so lifting leaves it where it is and the camera is idle.
    let (c, focus, _) = pinchSetup()
    var t = 0.0
    for spread in stride(from: 100.0, through: 130, by: 3) { c.touchesChanged(TouchSample(centroid: focus, spread: spread, count: 2), at: t); t += 1.0 / 120 }
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-9, "centred through the narrow part of the pinch")
    c.touchesChanged(TouchSample(centroid: focus, spread: 130, count: 2), at: t + 0.2)
    let before = c.camera
    c.touchesEnded(at: t + 0.2)
    XCTAssertEqual(c.phase, .idle)
    XCTAssertFalse(c.isAnimating)
    XCTAssertEqual(c.camera, before)
    c.step(at: t + 1)
    XCTAssertEqual(c.camera, before)
    // The same for a pan inside a zoomed-in page.
    c.jump(to: Camera(centre: Vec2(250, 1500), zoom: c.limits.fitZoom * 3, viewport: viewport))
    let zoomed = c.camera
    drag(c, from: Vec2(400, 800), to: Vec2(400, 700))
    let moved = c.camera
    XCTAssertNotEqual(moved, zoomed)
    XCTAssertEqual(c.phase, .idle)
    c.step(at: clock + 1)
    XCTAssertEqual(c.camera, moved)
  }

  func testOnePinchFingerLiftingDoesNotMoveThePage() {
    let (c, focus, _) = pinchSetup()
    var t = 0.0
    for spread in stride(from: 100.0, through: 250, by: 10) { c.touchesChanged(TouchSample(centroid: focus, spread: spread, count: 2), at: t); t += 1.0 / 120 }
    let before = c.camera
    c.touchesChanged(TouchSample(centroid: Vec2(640, 520), spread: 0, count: 1), at: t)   // one finger left, elsewhere
    XCTAssertEqual(c.camera.zoom, before.zoom, accuracy: 1e-12, "re-anchoring on the finger that stays does not move the camera")
    XCTAssertEqual(c.camera.centre.x, before.centre.x, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, before.centre.y, accuracy: 1e-9)
  }
}
