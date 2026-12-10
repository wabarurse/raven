import XCTest
import simd
@testable import InkCore

/// Gestures replayed against the movement controller on a fake clock: the same code path the
/// fingers drive on the iPad, with no UIKit.
final class MovementTests: XCTestCase {
  let viewport = Vec2(834, 1194)
  var clock = 0.0

  final class Spy: PullToAddDelegate {
    var requests = 0
    /// Keeps the pull alive: a driver holds its touch observers weakly.
    var pull: PullToAdd?
    func pullToAddDidRequestPage(_ pull: PullToAdd) { requests += 1 }
  }

  /// A pull-to-add watching `c`, with a delegate that counts requests.
  func makePull(_ c: MovementController) -> (pull: PullToAdd, spy: Spy) {
    let pull = PullToAdd(driver: c)
    let spy = Spy()
    pull.delegate = spy
    spy.pull = pull
    return (pull, spy)
  }

  func makeController(pages: Int = 5) -> MovementController {
    clock = 0
    let layout = NotebookLayout(pages: (0..<pages).map { _ in Page() })
    return MovementController(layout: layout, viewport: viewport)
  }

  /// One finger moving in a straight line at 60 Hz, then resting `rest` seconds (so no flick), then lifting.
  func drag(_ c: MovementDriver, from a: Vec2, to b: Vec2, duration: Double = 0.5, rest: Double = 0.2, lift: Bool = true) {
    let steps = max(Int(duration * 60), 1)
    for i in 0...steps {
      let f = Double(i) / Double(steps)
      c.touchesChanged(TouchSample(centroid: a + (b - a) * f, spread: 0, count: 1), at: clock + duration * f)
    }
    clock += duration
    // The finger rests (still touching) before it lifts.
    c.touchesChanged(TouchSample(centroid: b, spread: 0, count: 1), at: clock + rest)
    clock += rest
    if lift { c.touchesEnded(at: clock) }
  }

  /// Two fingers: centroid a -> b, spread s0 -> s1.
  func pinch(_ c: MovementDriver, from a: Vec2, to b: Vec2, spread s0: Double, to s1: Double, duration: Double = 0.5, rest: Double = 0.2) {
    let steps = Int(duration * 60)
    for i in 0...steps {
      let f = Double(i) / Double(steps)
      c.touchesChanged(TouchSample(centroid: a + (b - a) * f, spread: s0 + (s1 - s0) * f, count: 2), at: clock + duration * f)
    }
    clock += duration
    c.touchesChanged(TouchSample(centroid: b, spread: s1, count: 2), at: clock + rest)
    clock += rest
    c.touchesEnded(at: clock)
  }

  /// Steps at `hz` until the free phase ends (or `seconds` pass).
  @discardableResult
  func settle(_ c: MovementDriver, hz: Double = 120, seconds: Double = 12) -> Double {
    var elapsed = 0.0
    c.step(at: clock)
    while c.isAnimating && elapsed < seconds {
      clock += 1 / hz
      elapsed += 1 / hz
      c.step(at: clock)
    }
    return elapsed
  }

  // MARK: Opening

  func testOpensFitToWidthAtTheTop() {
    let c = makeController()
    XCTAssertEqual(c.camera.zoom, c.limits.fitZoom, accuracy: 1e-12)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-9)
    XCTAssertEqual(c.camera.visibleRect.minY, 0, accuracy: 1e-9)
    XCTAssertEqual(c.phase, .idle)
  }

  func testNoViewportYetThenFirstViewportOpensTheNotebook() {
    let layout = NotebookLayout(pages: [Page(), Page()])
    let c = MovementController(layout: layout)
    c.setViewport(viewport)
    XCTAssertEqual(c.camera.zoom, 834.0 * 0.65 / 612.0, accuracy: 1e-12)
    XCTAssertEqual(c.camera.visibleRect.minY, 0, accuracy: 1e-9)
  }

  // MARK: A Pencil on a coasting page

  func testStopMomentumEndsAFlingWhereThePageIs() {
    let c = makeController()
    // A flick: the finger moves fast and lifts without resting.
    for i in 0...6 { c.touchesChanged(TouchSample(centroid: Vec2(400, 900 - Double(i) * 90), spread: 0, count: 1), at: Double(i) / 120) }
    c.touchesEnded(at: 6.0 / 120)
    XCTAssertEqual(c.phase, .free)
    clock = 6.0 / 120
    c.step(at: clock)
    for _ in 0..<6 { clock += 1.0 / 120; c.step(at: clock) }
    XCTAssertEqual(c.phase, .free, "still coasting")
    let here = c.camera
    c.stopMomentum()
    XCTAssertEqual(c.camera, here, "stopping moves nothing")
    XCTAssertEqual(c.phase, .idle, "and nothing is left to animate")
    XCTAssertFalse(c.isAnimating)
    clock += 1.0 / 120
    c.step(at: clock)
    XCTAssertEqual(c.camera, here, "the page stays")
  }

  func testStopMomentumLeavesASpringBackToFinishItsWay() {
    let c = makeController()
    // Shove the page past the bottom and let go: a spring brings it back.
    c.jump(to: c.limits.bottomCamera)
    drag(c, from: Vec2(400, 900), to: Vec2(400, 500), duration: 0.3, rest: 0)
    XCTAssertEqual(c.phase, .free)
    c.stopMomentum()
    settle(c)
    XCTAssertEqual(c.phase, .idle)
    XCTAssertTrue(c.limits.isAtRest(c.camera), "the page came back inside its limits")
  }

  func testStopMomentumDoesNothingWhileTouchingOrAtRest() {
    let c = makeController()
    c.stopMomentum()
    XCTAssertEqual(c.phase, .idle)
    c.touchesChanged(TouchSample(centroid: Vec2(400, 800), spread: 0, count: 1), at: 0)
    c.stopMomentum()
    XCTAssertEqual(c.phase, .touching)
  }

  // MARK: Pan

  func testOneFingerPanFollowsTheFingerExactly() {
    let c = makeController()
    let start = c.camera
    drag(c, from: Vec2(400, 800), to: Vec2(400, 500))
    XCTAssertEqual(c.camera.centre.y - start.centre.y, 300 / start.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, start.centre.x, accuracy: 1e-9)
    XCTAssertEqual(c.camera.zoom, start.zoom)
    // The finger rested before lifting: no momentum, nothing left to do.
    XCTAssertEqual(c.phase, .idle)
  }

  func testPageUnderTheFingerStaysUnderTheFingerThroughoutAPan() {
    let c = makeController()
    let p = c.camera.notebookPoint(fromView: Vec2(300, 700))
    for i in 0...30 {
      let pos = Vec2(300, 700 - Double(i) * 8)
      c.touchesChanged(TouchSample(centroid: pos, spread: 0, count: 1), at: Double(i) / 60)
      let seen = c.camera.viewPoint(fromNotebook: p)
      XCTAssertEqual(seen.x, pos.x, accuracy: 1e-6)
      XCTAssertEqual(seen.y, pos.y, accuracy: 1e-6)
    }
  }

  func testTwoFingerPanMovesLikeOne() {
    let c = makeController()
    let start = c.camera
    pinch(c, from: Vec2(417, 800), to: Vec2(417, 600), spread: 80, to: 80)
    XCTAssertEqual(c.camera.centre.y - start.centre.y, 200 / start.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.zoom, start.zoom, accuracy: 1e-12)
  }

  // MARK: Zoom

  func testPinchZoomsAboutTheFingersAndKeepsThePointUnderThem() {
    let c = makeController()
    let mid = Vec2(500, 400)
    let p = c.camera.notebookPoint(fromView: mid)
    let z0 = c.camera.zoom
    pinch(c, from: mid, to: mid, spread: 100, to: 200)
    XCTAssertEqual(c.camera.zoom, z0 * 2, accuracy: 1e-9)
    let seen = c.camera.viewPoint(fromNotebook: p)
    XCTAssertEqual(seen.x, mid.x, accuracy: 1e-6)
    XCTAssertEqual(seen.y, mid.y, accuracy: 1e-6)
  }

  func testPinchAndPanAtTheSameTime() {
    let c = makeController()
    let a = Vec2(450, 500), b = Vec2(380, 760)
    let p = c.camera.notebookPoint(fromView: a)
    let z0 = c.camera.zoom
    pinch(c, from: a, to: b, spread: 90, to: 270)
    XCTAssertEqual(c.camera.zoom, z0 * 3, accuracy: 1e-9)
    let seen = c.camera.viewPoint(fromNotebook: p)
    XCTAssertEqual(seen.x, b.x, accuracy: 1e-6)
    XCTAssertEqual(seen.y, b.y, accuracy: 1e-6)
  }

  func testPinchIsReversible() {
    let c = makeController()
    let start = c.camera
    let mid = Vec2(420, 600)
    pinch(c, from: mid, to: mid, spread: 100, to: 250, rest: 0.2)
    pinch(c, from: mid, to: mid, spread: 250, to: 100, rest: 0.2)
    XCTAssertEqual(c.camera.zoom, start.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, start.centre.y, accuracy: 1e-6)
  }

  func testZoomInStopsAtTheMaximumWithABounce() {
    let c = makeController()
    let mid = Vec2(417, 597)
    // Fingers still down: past the limit but pulled back by the band.
    for i in 0...40 {
      let s = 100 + Double(i) * 40   // up to 16x
      c.touchesChanged(TouchSample(centroid: mid, spread: s, count: 2), at: Double(i) / 60)
    }
    XCTAssertGreaterThan(c.camera.zoom, c.limits.maxZoom)
    XCTAssertLessThan(c.camera.zoom, c.limits.maxZoom * 3.0001)
    clock = 41.0 / 60
    c.touchesChanged(TouchSample(centroid: mid, spread: 1700, count: 2), at: clock + 0.2)
    clock += 0.2
    c.touchesEnded(at: clock)
    XCTAssertTrue(c.isAnimating)
    settle(c)
    XCTAssertEqual(c.camera.zoom, c.limits.maxZoom, accuracy: 1e-9)
    XCTAssertEqual(c.phase, .idle)
  }

  /// The bounce back from past the maximum zooms about the pinch point: the page point under the
  /// fingers' last centroid stays there through every frame (well inside the page, no clamping).
  func testZoomBounceKeepsThePinchPointInPlace() {
    let c = makeController()
    let mid = Vec2(300, 500)
    // 2.2 x past the maximum (which is about 9.5 x the fit).
    pinch(c, from: mid, to: mid, spread: 50, to: 50 * (c.limits.maxZoom / c.limits.fitZoom) * 2.2)
    XCTAssertGreaterThan(c.camera.zoom, c.limits.maxZoom * 1.3)
    let p = c.camera.notebookPoint(fromView: mid)
    c.step(at: clock)
    var worst = 0.0
    while c.isAnimating {
      clock += 1.0 / 120
      c.step(at: clock)
      worst = max(worst, simd_length(c.camera.viewPoint(fromNotebook: p) - mid))
    }
    XCTAssertEqual(c.camera.zoom, c.limits.maxZoom, accuracy: 1e-9)
    XCTAssertLessThan(worst, 0.01, "the pinch point did not swim during the bounce")
  }

  func testBelowFitSpringsBackToFitAndStaysCentred() {
    let c = makeController()
    let start = c.camera
    let mid = Vec2(600, 300)
    pinch(c, from: mid, to: mid, spread: 200, to: 80)
    XCTAssertLessThan(c.camera.zoom, c.limits.fitZoom)
    XCTAssertGreaterThan(c.camera.zoom, c.limits.fitZoom * 0.4)
    XCTAssertTrue(c.isAnimating)
    settle(c)
    XCTAssertEqual(c.camera.zoom, c.limits.fitZoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-6)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
    XCTAssertEqual(c.phase, .idle)
    XCTAssertGreaterThanOrEqual(c.camera.centre.y, start.centre.y - 1e-6)
  }

  /// Pinched below the fit near the top, the camera springs as one to where it rests: the fit,
  /// about the pinch point, clamped. It must not chase the moving top edge and then coast on with
  /// the spring's velocity (it used to creep ~200 units down the notebook over two seconds).
  func testBelowFitSpringsBackAboutThePinchPointWithoutCreepingOn() {
    let c = makeController()
    let mid = Vec2(417, 600)
    pinch(c, from: mid, to: mid, spread: 250, to: 100)
    XCTAssertLessThan(c.camera.zoom, c.limits.fitZoom * 0.8)
    let expected = c.limits.clamp(c.camera.zoomed(to: c.limits.fitZoom, about: mid))
    var lowest = c.camera.centre.y, highest = c.camera.centre.y
    c.step(at: clock)
    var elapsed = 0.0
    while c.isAnimating && elapsed < 5 {
      clock += 1.0 / 120; elapsed += 1.0 / 120
      c.step(at: clock)
      lowest = min(lowest, c.camera.centre.y); highest = max(highest, c.camera.centre.y)
    }
    XCTAssertEqual(c.camera.zoom, c.limits.fitZoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-6)
    XCTAssertEqual(c.camera.centre.y, expected.centre.y, accuracy: 0.05)
    XCTAssertLessThanOrEqual(highest, max(expected.centre.y, lowest) + 0.05, "no overshoot past the resting place")
    XCTAssertLessThan(elapsed, 1.0, "the spring-back is over within a second")
  }

  func testDraggingTheNarrowPageSidewaysSpringsBackToTheMiddle() {
    let c = makeController()
    let mid = Vec2(417, 597)
    // Pinched below the fit (the page is narrower than the screen) and, still holding, one finger
    // lifts and the other drags sideways. (At the fit itself a one-finger drag no longer moves the
    // page sideways at all, O2: see testDiagonalOneFingerPanAtTheFitDoesNotMoveSideways.)
    for i in 0...30 {
      let f = Double(i) / 30
      c.touchesChanged(TouchSample(centroid: mid, spread: 200 - 100 * f, count: 2), at: clock)
      clock += 1.0 / 60
    }
    XCTAssertLessThan(c.camera.zoom, c.limits.fitZoom * 0.8)
    for i in 0...30 {
      let f = Double(i) / 30
      c.touchesChanged(TouchSample(centroid: Vec2(200 + 300 * f, 600), spread: 0, count: 1), at: clock)
      clock += 1.0 / 60
    }
    // Pulled off-centre while the finger is down (rubber band: less than the finger moved).
    XCTAssertFalse(c.limits.isAtRest(c.camera))
    XCTAssertTrue(c.camera.centre.x < 306)
    XCTAssertGreaterThan(c.camera.centre.x, 306 - 300 / c.camera.zoom)
    for _ in 0..<12 { c.touchesChanged(TouchSample(centroid: Vec2(500, 600), spread: 0, count: 1), at: clock); clock += 1.0 / 60 }
    c.touchesEnded(at: clock)
    settle(c)
    XCTAssertEqual(c.camera.zoom, c.limits.fitZoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-6)
  }

  // MARK: Sideways at the fit (O2)

  /// The zoom at which the content is exactly as wide as the screen. Before the page fit dropped
  /// to ravenh's 0.65 of the width this was the fit; the sideways band (O2) is about content that
  /// exactly fits the screen, as a native scroll view's does, so these tests run here. At the
  /// 0.65 fit itself the page is narrower than the screen and bands like any narrow page (see
  /// `testDraggingThePageAtTheFitSidewaysSpringsBackToTheMiddle`).
  func edgeToEdgeZoom(_ c: MovementController) -> Double { viewport.x / c.layout.content.width }

  /// A page at the 0.65 fit is narrower than the screen: a sideways drag pulls it off-centre (rubber
  /// band) and it springs back, as step 1 did.
  func testDraggingThePageAtTheFitSidewaysSpringsBackToTheMiddle() {
    let c = makeController()
    XCTAssertLessThan(c.layout.content.width * c.camera.zoom, viewport.x * 0.7, "the fit page is 0.65 of the screen")
    drag(c, from: Vec2(200, 600), to: Vec2(500, 600))
    XCTAssertFalse(c.limits.isAtRest(c.camera))
    XCTAssertTrue(c.camera.centre.x < 306)
    XCTAssertGreaterThan(c.camera.centre.x, 306 - 300 / c.camera.zoom)
    settle(c)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-6)
  }

  /// A diagonal one-finger drag with the page exactly as wide as the screen does not move it sideways at all.
  func testDiagonalOneFingerPanAtTheEdgeToEdgeZoomDoesNotMoveSideways() {
    let c = makeController()
    c.jump(to: Camera(centre: Vec2(306, 1000), zoom: edgeToEdgeZoom(c), viewport: viewport))
    let start = c.camera
    for i in 0...30 {
      let f = Double(i) / 30
      c.touchesChanged(TouchSample(centroid: Vec2(400 - 60 * f, 800 - 300 * f), spread: 0, count: 1), at: f * 0.5)
      XCTAssertEqual(c.camera.centre.x, start.centre.x, accuracy: 1e-9)
    }
    XCTAssertEqual(c.camera.centre.y - start.centre.y, 300 / start.zoom, accuracy: 1e-9)
  }

  /// The band strength is 0 where the page is exactly as wide as the screen, 1 well on either side, and has no step in between.
  func testSidewaysBandStrengthIsContinuousAcrossTheEdgeToEdgeZoom() {
    let layout = NotebookLayout(pages: [Page()])
    let limits = CameraLimits(layout: layout, viewport: viewport)
    let fit = viewport.x / layout.content.width
    XCTAssertEqual(limits.sidewaysBandStrength(zoom: fit), 0, accuracy: 1e-12)
    XCTAssertEqual(limits.sidewaysBandStrength(zoom: fit * 2), 1)
    XCTAssertEqual(limits.sidewaysBandStrength(zoom: fit * 0.5), 1)
    var previous = limits.sidewaysBandStrength(zoom: fit * 0.9)
    for i in 1...200 {
      let z = fit * (0.9 + 0.2 * Double(i) / 200)
      let s = limits.sidewaysBandStrength(zoom: z)
      XCTAssertLessThan(abs(s - previous), 0.2, "no step near the fit")
      previous = s
    }
    XCTAssertEqual(limits.sidewaysBandStrength(zoom: fit * 1.0001), limits.sidewaysBandStrength(zoom: fit * 0.9999), accuracy: 1e-3, "symmetric about the fit")
  }

  /// Zoomed in, the page edge still bands sideways like a scroll view's; just past the edge-to-edge zoom it barely moves.
  func testSidewaysBandReturnsAsTheZoomLeavesTheEdgeToEdgeZoom() {
    func shown(zoomFactor: Double) -> Double {
      let c = makeController()
      c.jump(to: Camera(centre: Vec2(306, 600), zoom: edgeToEdgeZoom(c) * zoomFactor, viewport: viewport))
      let edge = c.limits.centreRange(axis: 0, zoom: c.camera.zoom).lower
      for i in 0...20 {
        c.touchesChanged(TouchSample(centroid: Vec2(100 + 30 * Double(i), 600), spread: 0, count: 1), at: Double(i) / 60)
      }
      return edge - c.camera.centre.x
    }
    XCTAssertEqual(shown(zoomFactor: 1.0005), 0, accuracy: 0.5)
    XCTAssertGreaterThan(shown(zoomFactor: 2), 5)
    XCTAssertLessThan(shown(zoomFactor: 1.0005), shown(zoomFactor: 1.05))
  }

  /// Two fingers pull the page sideways where it is as wide as the screen; one of them lifts and the other carries on:
  /// the page stays where it is under the finger (it used to jump the whole band back in one frame).
  func testLiftingOneOfTwoFingersAtTheEdgeToEdgeZoomDoesNotJumpSideways() {
    for factor in [1.0, 1.002, 1.05] {
      let c = makeController()
      c.jump(to: Camera(centre: Vec2(306, 600), zoom: edgeToEdgeZoom(c) * factor, viewport: viewport))
      var t = 0.0
      for i in 0...20 { c.touchesChanged(TouchSample(centroid: Vec2(400 + 8 * Double(i), 600), spread: 100, count: 2), at: t); t += 1.0 / 60 }
      let before = c.camera.centre.x
      XCTAssertGreaterThan((306 - before) * c.camera.zoom, 50, "pulled sideways by two fingers")
      c.touchesChanged(TouchSample(centroid: Vec2(560, 600), spread: 0, count: 1), at: t)
      XCTAssertEqual(c.camera.centre.x, before, accuracy: 1e-9, "zoom x \(factor): no jump when one finger lifts")
      c.touchesEnded(at: t + 0.2)
      settle(c)
      XCTAssertTrue(c.limits.isAtRest(c.camera), "and it springs back inside its range after the last finger lifts")
    }
  }

  /// Two fingers keep the full band at the fit, so a pinch about an off-centre point is not cut short.
  func testTwoFingersKeepTheSidewaysBandAtTheFit() {
    let c = makeController()
    let start = c.camera
    c.touchesChanged(TouchSample(centroid: Vec2(400, 600), spread: 100, count: 2), at: 0)
    c.touchesChanged(TouchSample(centroid: Vec2(250, 600), spread: 100, count: 2), at: 0.1)
    XCTAssertGreaterThan(abs(c.camera.centre.x - start.centre.x), 1)
  }

  // MARK: Edges

  func testPastTheTopTheContentFollowsLessThanTheFingerAndSpringsBack() {
    let c = makeController()
    drag(c, from: Vec2(400, 300), to: Vec2(400, 700))
    let shown = -c.bottomOvershootTop * c.camera.zoom
    XCTAssertGreaterThan(shown, 0)
    XCTAssertLessThan(shown, 400)
    XCTAssertTrue(c.isAnimating)
    settle(c)
    XCTAssertEqual(c.camera.visibleRect.minY, 0, accuracy: 1e-6)
    XCTAssertEqual(c.phase, .idle)
  }

  // MARK: Momentum

  func testFlickCoastsByTheDecayDistanceAndStops() {
    let c = makeController()
    let z = c.camera.zoom
    // 150 points in 0.1 s = 1500 pt/s, lifted while still moving.
    drag(c, from: Vec2(400, 900), to: Vec2(400, 750), duration: 0.1, rest: 0, lift: false)
    let atLift = c.camera.centre.y
    c.touchesEnded(at: clock)
    XCTAssertTrue(c.isAnimating)
    settle(c)
    let coast = c.camera.centre.y - atLift
    XCTAssertEqual(coast, Decay.travel(velocity: 1500) / z, accuracy: 8 / z)
    XCTAssertEqual(c.phase, .idle)
  }

  func testMomentumIsTheSameAt60And120Hz() {
    func run(hz: Double) -> Double {
      let c = makeController()
      drag(c, from: Vec2(400, 900), to: Vec2(400, 700), duration: 0.12, rest: 0, lift: false)
      c.touchesEnded(at: clock)
      settle(c, hz: hz)
      return c.camera.centre.y
    }
    XCTAssertEqual(run(hz: 60), run(hz: 120), accuracy: 0.5)
  }

  func testFlickIntoTheEndSpringsBackToTheEdge() {
    let c = makeController()
    c.jump(to: c.limits.bottomCamera)
    drag(c, from: Vec2(400, 900), to: Vec2(400, 600), duration: 0.1, rest: 0, lift: false)
    c.touchesEnded(at: clock)
    settle(c)
    XCTAssertEqual(c.camera.visibleRect.maxY, c.layout.content.maxY, accuracy: 1e-6)
  }

  func testANewTouchInterruptsMomentumWhereItIs() {
    let c = makeController()
    drag(c, from: Vec2(400, 900), to: Vec2(400, 600), duration: 0.1, rest: 0, lift: false)
    c.touchesEnded(at: clock)
    c.step(at: clock)
    for _ in 0..<24 { clock += 1.0 / 120; c.step(at: clock) }
    XCTAssertTrue(c.isAnimating)
    let here = c.camera
    c.touchesChanged(TouchSample(centroid: Vec2(300, 500), spread: 0, count: 1), at: clock)
    XCTAssertEqual(c.phase, .touching)
    XCTAssertEqual(c.camera.zoom, here.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, here.centre.y, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, here.centre.x, accuracy: 1e-9)
    // Held still, then lifted: nothing carries on.
    c.touchesChanged(TouchSample(centroid: Vec2(300, 500), spread: 0, count: 1), at: clock + 0.3)
    clock += 0.3
    c.touchesEnded(at: clock)
    XCTAssertEqual(c.phase, .idle)
    XCTAssertEqual(c.camera.centre.y, here.centre.y, accuracy: 1e-9)
  }

  func testAnimationEndsAndTheControllerIsIdle() {
    let c = makeController()
    drag(c, from: Vec2(400, 900), to: Vec2(400, 500), duration: 0.15, rest: 0, lift: false)
    c.touchesEnded(at: clock)
    let elapsed = settle(c)
    XCTAssertLessThan(elapsed, 6)
    XCTAssertFalse(c.isAnimating)
    // Stepping when idle does nothing.
    let cam = c.camera
    c.step(at: clock + 1)
    XCTAssertEqual(c.camera, cam)
  }

  func testObserversAreToldOnEveryChange() {
    final class Counter: CameraObserver {
      var n = 0
      func cameraDidChange(_ source: CameraSource) { n += 1 }
    }
    let c = makeController()
    let counter = Counter()
    c.cameraObservers.add(counter)
    drag(c, from: Vec2(400, 800), to: Vec2(400, 500))
    XCTAssertGreaterThan(counter.n, 30)
  }

  // MARK: Pull to add a page

  func testPullPastTheLastPageAndReleaseRequestsAPage() {
    let c = makeController()
    let (pull, spy) = makePull(c)
    c.jump(to: c.limits.bottomCamera)
    drag(c, from: Vec2(400, 900), to: Vec2(400, 600), duration: 0.5, rest: 0.2, lift: false)
    XCTAssertGreaterThanOrEqual(c.bottomOvershoot, PullToAdd.threshold)
    XCTAssertTrue(pull.isArmed)
    c.touchesEnded(at: clock)
    XCTAssertEqual(spy.requests, 1)
  }

  /// A flick up at the end of the notebook passes the threshold only in its last few
  /// milliseconds: it springs back and adds nothing.
  func testAFlickPastTheEndDoesNotAddAPage() {
    let c = makeController()
    let (pull, spy) = makePull(c)
    c.jump(to: c.limits.bottomCamera)
    drag(c, from: Vec2(400, 1000), to: Vec2(400, 600), duration: 0.12, rest: 0.0, lift: false)
    XCTAssertGreaterThanOrEqual(c.bottomOvershoot, PullToAdd.threshold)
    XCTAssertFalse(pull.isArmed, "past the threshold, but not for long enough")
    c.touchesEnded(at: clock + 0.008)
    settle(c)
    XCTAssertEqual(spy.requests, 0)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
  }

  func testAShortPullDoesNotAddAPage() {
    let c = makeController()
    let (pull, spy) = makePull(c)
    c.jump(to: c.limits.bottomCamera)
    drag(c, from: Vec2(400, 900), to: Vec2(400, 750), duration: 0.5, rest: 0.2)
    XCTAssertEqual(spy.requests, 0)
    settle(c)
    XCTAssertEqual(c.camera.visibleRect.maxY, c.layout.content.maxY, accuracy: 1e-6)
  }

  func testPullingPastThenBackBeforeReleaseCancels() {
    let c = makeController()
    let (pull, spy) = makePull(c)
    c.jump(to: c.limits.bottomCamera)
    drag(c, from: Vec2(400, 900), to: Vec2(400, 600), duration: 0.5, rest: 0, lift: false)
    XCTAssertTrue(pull.isArmed)
    drag(c, from: Vec2(400, 600), to: Vec2(400, 820), duration: 0.4, rest: 0.2, lift: false)
    XCTAssertFalse(pull.isArmed)
    c.touchesEnded(at: clock)
    XCTAssertEqual(spy.requests, 0)
  }

  func testACancelledPullAddsNothingAndTheObserverIsToldTheHintChanged() {
    final class Hint: PullToAddObserver {
      var changes = 0
      func pullToAddDidChange(_ pull: PullToAdd) { changes += 1 }
    }
    let c = makeController()
    let (pull, spy) = makePull(c)
    let hint = Hint()
    pull.observers.add(hint)
    c.jump(to: c.limits.bottomCamera)
    drag(c, from: Vec2(400, 900), to: Vec2(400, 600), duration: 0.5, rest: 0.2, lift: false)
    XCTAssertTrue(pull.isArmed)
    XCTAssertGreaterThan(hint.changes, 0, "told when the hint became armed")
    c.touchesCancelled(at: clock)
    XCTAssertEqual(spy.requests, 0)
    XCTAssertFalse(pull.isArmed)
    settle(c)
    XCTAssertEqual(pull.progress, 0)
  }

  func testPullProgressReachesOneAtTheThreshold() {
    let c = makeController()
    let (pull, _) = makePull(c)
    c.jump(to: c.limits.bottomCamera)
    XCTAssertEqual(pull.progress, 0)
    drag(c, from: Vec2(400, 900), to: Vec2(400, 600), duration: 0.5, rest: 0.1, lift: false)
    XCTAssertGreaterThanOrEqual(pull.progress, 1)
  }

  func testSessionAddsAPageAndGlidesToIt() {
    let doc = Document(pageCount: 2)
    let session = NotebookSession(document: doc, viewport: viewport)
    let c = session.movement
    c.jump(to: c.limits.bottomCamera)
    clock = 0
    drag(c, from: Vec2(400, 900), to: Vec2(400, 560), duration: 0.5, rest: 0.2)
    XCTAssertEqual(doc.pages.count, 3)
    XCTAssertEqual(session.layout.frames.count, 3)
    XCTAssertTrue(c.isAnimating)
    settle(c)
    // The glide puts the new page's top padding at the top of the screen, unless that is past the
    // end of the notebook: at the 0.65 fit a Letter page is 701 pt of a 1194 pt screen, so the
    // view stops at the bottom with the whole new page showing.
    let top = session.layout.frames[2].rect.minY - session.metrics.topPadding
    let end = session.layout.content.maxY - c.camera.visibleRect.height
    XCTAssertEqual(c.camera.visibleRect.minY, min(top, end), accuracy: 0.01)
    XCTAssertGreaterThanOrEqual(c.camera.visibleRect.maxY, session.layout.frames[2].rect.maxY - 1e-6, "the whole new page shows")
    XCTAssertEqual(c.camera.zoom, c.limits.fitZoom, accuracy: 1e-9)
    XCTAssertEqual(c.phase, .idle)
  }

  /// O7: a pull released while pinched below the fit still glides to the new page (the zoom
  /// bounce used to restart and drop the glide target).
  func testPullReleasedBelowTheFitStillGlidesToTheNewPage() {
    let doc = Document(pageCount: 2)
    let session = NotebookSession(document: doc, viewport: viewport)
    let c = session.movement
    c.jump(to: c.limits.bottomCamera)
    let steps = 30
    for i in 0...steps {
      let f = Double(i) / Double(steps)
      c.touchesChanged(TouchSample(centroid: Vec2(417, 900 - 500 * f), spread: 200 - 60 * f, count: 2), at: 0.5 * f)
    }
    c.touchesChanged(TouchSample(centroid: Vec2(417, 400), spread: 140, count: 2), at: 0.7)
    XCTAssertLessThan(c.camera.zoom, c.limits.fitZoom, "pinched below the fit")
    XCTAssertTrue(session.pull.isArmed, "pulled far enough, for long enough")
    c.touchesEnded(at: 0.7)
    XCTAssertEqual(doc.pages.count, 3)
    clock = 0.7
    settle(c)
    XCTAssertEqual(c.camera.zoom, c.limits.fitZoom, accuracy: 1e-9)
    // The top of the new page, unless that is past the end of the notebook (at the 0.65 fit the
    // screen is taller than a page plus its padding): then the view stops at the bottom.
    let top = session.layout.frames[2].rect.minY - session.metrics.topPadding
    let end = session.layout.content.maxY - c.camera.visibleRect.height
    XCTAssertEqual(c.camera.visibleRect.minY, min(top, end), accuracy: 0.01, "the view glided to the new page")
    XCTAssertGreaterThanOrEqual(c.camera.visibleRect.maxY, session.layout.frames[2].rect.maxY - 1e-6, "the whole new page shows")
    XCTAssertEqual(c.phase, .idle)
  }

  /// O8: a resize in the middle of a fling keeps the momentum (no stop, no snap).
  func testResizeDuringAFlingKeepsCoasting() {
    let c = makeController()
    drag(c, from: Vec2(400, 900), to: Vec2(400, 600), duration: 0.1, rest: 0, lift: false)
    c.touchesEnded(at: clock)
    c.step(at: clock)
    for _ in 0..<6 { clock += 1.0 / 120; c.step(at: clock) }
    let before = c.camera.centre
    c.setViewport(Vec2(1194, 834))
    XCTAssertEqual(c.camera.centre, before, "the centre did not jump")
    XCTAssertEqual(c.phase, .free, "still coasting")
    clock += 1.0 / 120
    c.step(at: clock)
    XCTAssertGreaterThan(c.camera.centre.y, before.y, "and it carried on")
    settle(c)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
  }

  /// O8: a resize while the page springs back from past the top does not snap it to the edge.
  func testResizeDuringASpringBackDoesNotSnap() {
    let c = makeController()
    drag(c, from: Vec2(400, 300), to: Vec2(400, 700), duration: 0.5, rest: 0.2)
    c.step(at: clock)
    for _ in 0..<8 { clock += 1.0 / 120; c.step(at: clock) }
    let before = c.camera
    XCTAssertLessThan(before.centre.y, c.limits.centreRange(axis: 1, zoom: before.zoom).lower, "still past the top")
    // A split-view resize (narrower: the fit zoom drops, so the centre is still past the top; a
    // rotation to landscape would put this centre inside the new range, where it simply stays).
    c.setViewport(Vec2(700, 1194))
    XCTAssertLessThan(c.camera.centre.y, c.limits.centreRange(axis: 1, zoom: c.camera.zoom).lower, "still past the new top")
    XCTAssertEqual(c.camera.centre.y, before.centre.y, accuracy: 1e-9)
    XCTAssertEqual(c.phase, .free)
    settle(c)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
    XCTAssertEqual(c.camera.visibleRect.minY, 0, accuracy: 1e-6)
  }

  /// O8: a resize during the zoom bounce re-aims it at the new limits.
  func testResizeDuringAZoomBounceLandsOnTheNewMaximum() {
    let c = makeController()
    let mid = Vec2(300, 500)
    // 2.2 x past the maximum (which is about 9.5 x the fit).
    pinch(c, from: mid, to: mid, spread: 50, to: 50 * (c.limits.maxZoom / c.limits.fitZoom) * 2.2)
    c.step(at: clock)
    for _ in 0..<5 { clock += 1.0 / 120; c.step(at: clock) }
    XCTAssertGreaterThan(c.camera.zoom, c.limits.maxZoom)
    // Narrower (split view): the new maximum is lower, so the bounce must land on it. (A rotation to
    // landscape raises the maximum above this zoom, and the bounce simply ends where it is.)
    c.setViewport(Vec2(700, 1194))
    XCTAssertGreaterThan(c.camera.zoom, c.limits.maxZoom)
    XCTAssertEqual(c.phase, .free)
    settle(c)
    XCTAssertEqual(c.camera.zoom, c.limits.maxZoom, accuracy: 1e-9)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
  }

  /// O8: a rotation while a pinch below the fit springs back lands on the new fit (it used to stop
  /// where the old bounce was, zoomed in 1.37 x the new fit after a turn to portrait).
  func testRotationDuringTheSpringBackToTheFitLandsOnTheNewFit() {
    let c = makeController()
    c.setViewport(Vec2(1194, 834))
    let mid = Vec2(597, 417)
    pinch(c, from: mid, to: mid, spread: 200, to: 120)
    c.step(at: clock)
    for _ in 0..<5 { clock += 1.0 / 120; c.step(at: clock) }
    XCTAssertLessThan(c.camera.zoom, c.limits.fitZoom, "still below the landscape fit")
    c.setViewport(viewport)
    XCTAssertGreaterThan(c.camera.zoom, c.limits.fitZoom, "inside the portrait limits now")
    XCTAssertEqual(c.phase, .free)
    settle(c)
    XCTAssertEqual(c.camera.zoom, c.limits.fitZoom, accuracy: 1e-9)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
  }

  // MARK: Rotation, resize

  func testRotationKeepsThePointUnderTheScreenCentre() {
    let c = makeController()
    // 3x the fit: the page is wider than the screen in both orientations, so x is a real range.
    // (At 2x it is wider than the portrait screen only: see the next test.)
    c.jump(to: Camera(centre: Vec2(250, 1500), zoom: c.limits.fitZoom * 3, viewport: viewport))
    let before = c.camera
    c.setViewport(Vec2(1194, 834))
    XCTAssertEqual(c.camera.centre.x, before.centre.x, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, before.centre.y, accuracy: 1e-9)
    XCTAssertEqual(c.camera.zoom, before.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.viewport, Vec2(1194, 834))
    c.setViewport(viewport)
    XCTAssertEqual(c.camera.centre.y, before.centre.y, accuracy: 1e-9)
  }

  func testRotationToAScreenWiderThanTheZoomedPageCentresIt() {
    let c = makeController()
    // 2x the portrait fit: the page is 1084 pt, wider than the 834 pt portrait screen (x pans) but
    // narrower than the 1194 pt landscape one, so landscape centres it like ravenh; zoom and y stay.
    c.jump(to: Camera(centre: Vec2(250, 1500), zoom: c.limits.fitZoom * 2, viewport: viewport))
    let before = c.camera
    XCTAssertEqual(before.centre.x, 250, accuracy: 1e-9)
    c.setViewport(Vec2(1194, 834))
    XCTAssertEqual(c.camera.zoom, before.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, before.centre.y, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-9)
    XCTAssertTrue(c.limits.isAtRest(c.camera))
    c.setViewport(viewport)
    XCTAssertEqual(c.camera.zoom, before.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, before.centre.y, accuracy: 1e-9)
  }

  func testRotationAtTheFitFollowsTheNewFit() {
    let c = makeController()
    c.jump(to: Camera(centre: Vec2(306, 1500), zoom: c.limits.fitZoom, viewport: viewport))
    c.setViewport(Vec2(1194, 834))
    XCTAssertEqual(c.camera.zoom, 1194.0 * 0.65 / 612, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.y, 1500, accuracy: 1e-9)
    XCTAssertEqual(c.camera.centre.x, 306, accuracy: 1e-6)
  }

  func testResizeClampsACameraThatNoLongerFits() {
    let c = makeController()
    c.jump(to: c.limits.bottomCamera)
    c.setViewport(Vec2(1194, 2000))
    XCTAssertTrue(c.limits.isAtRest(c.camera))
  }

  // MARK: New touch cancels a glide / spring

  func testATouchDuringTheZoomBounceTakesOver() {
    let c = makeController()
    let mid = Vec2(417, 597)
    pinch(c, from: mid, to: mid, spread: 200, to: 90)
    for _ in 0..<6 { clock += 1.0 / 120; c.step(at: clock) }
    XCTAssertTrue(c.isAnimating)
    let here = c.camera
    c.touchesChanged(TouchSample(centroid: Vec2(300, 300), spread: 0, count: 1), at: clock)
    XCTAssertEqual(c.camera.zoom, here.zoom, accuracy: 1e-9)
    XCTAssertEqual(c.phase, .touching)
  }
}

extension MovementController {
  /// Screen points the camera is pulled above the top of the content (positive past the top).
  var bottomOvershootTop: Double {
    let range = limits.centreRange(axis: 1, zoom: camera.zoom)
    return min(camera.centre.y - range.lower, 0)
  }
}
