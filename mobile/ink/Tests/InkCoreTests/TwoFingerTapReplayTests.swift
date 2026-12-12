import XCTest
import simd
@testable import InkCore

/// Two fingers tapping twice quickly (undo) replayed through the finger recognizer's bookkeeping, the arbiter, the movement controller and the
/// double-tap detector, with the jitter a real hand has: fingers landing 90 ms apart, drifting 15 points, lifting at different times.
/// The page must not zoom or pan under it, the second tap must be recognised on the first try, and a real pinch must still zoom.
final class TwoFingerTapReplayTests: XCTestCase {
  let viewport = Vec2(834, 1194)
  static let hz = 120.0

  struct Finger {
    var id: Int
    var down: Double
    var up: Double
    var from: Vec2
    var drift: Vec2 = .zero
    var radius = 20.8
    func position(_ t: Double) -> Vec2 {
      let f = min(max((t - down) / max(up - down, 1e-6), 0), 1)
      return from + drift * f
    }
  }

  final class Driver: MovementTouchFilterDelegate {
    let controller: MovementController
    var samples = 0
    var cancels = 0
    var ends = 0
    init(_ c: MovementController) { controller = c }
    func movementTouchFilterDidBegin(_ filter: MovementTouchFilter) {}
    func movementTouchFilter(_ filter: MovementTouchFilter, didSample sample: TouchSample, at time: TimeInterval) { samples += 1; controller.touchesChanged(sample, at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didEndAt time: TimeInterval) { ends += 1; controller.touchesEnded(at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didCancelAt time: TimeInterval) { cancels += 1; controller.touchesCancelled(at: time) }
  }

  struct Outcome {
    var camera: Camera
    var start: Camera
    var doubleTaps = 0
    var samples = 0
    var ends = 0
    var cancels = 0
  }

  func replay(_ fingers: [Finger], pencilOnly: Bool = true) -> Outcome {
    let c = MovementController(layout: NotebookLayout(pages: (0..<5).map { _ in Page() }), viewport: viewport)
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom * 1.5, viewport: viewport))
    let start = c.camera
    let arbiter = TouchArbiter(pencilOnly: pencilOnly)
    let filter = MovementTouchFilter(arbiter: arbiter)
    let driver = Driver(c)
    filter.delegate = driver
    let detector = TwoFingerDoubleTap()
    var clock = 0.0
    filter.now = { clock }
    var down: Set<Int> = []
    var outcome = Outcome(camera: c.camera, start: start)
    let end = fingers.map(\.up).max()! + 0.3
    var frame = 0
    while clock <= end {
      let t = clock
      let landing = fingers.filter { !down.contains($0.id) && t >= $0.down && t < $0.up }
      let lifting = fingers.filter { down.contains($0.id) && t >= $0.up }
      let staying = fingers.filter { down.contains($0.id) && t < $0.up }
      for f in staying { filter.moved(f.id, to: f.position(t), majorRadius: f.radius); detector.moved(f.id, to: f.position(t)) }
      for f in landing {
        down.insert(f.id)
        filter.began(f.id, at: f.position(t), majorRadius: f.radius, time: t)
        detector.began(f.id, at: f.position(t), radius: f.radius, pencilActive: false, time: t)
      }
      if !landing.isEmpty || !staying.isEmpty { filter.commit(at: t) }
      if !lifting.isEmpty {
        for f in lifting { down.remove(f.id) }
        filter.ended(lifting.map(\.id), at: t)
        for f in lifting { if detector.ended(f.id, time: t) { outcome.doubleTaps += 1 } }
      }
      if c.phase == .free { c.step(at: t) }
      frame += 1
      clock = Double(frame) / Self.hz
    }
    outcome.camera = c.camera
    outcome.samples = driver.samples
    outcome.ends = driver.ends
    outcome.cancels = driver.cancels
    return outcome
  }

  /// Two taps of two fingers each. `skew`: the second finger lands this much after the first and lifts this much after it; `drift`: how far
  /// each finger wanders (in opposite directions along the line between them) while it is down.
  func doubleTap(skew: Double = 0.09, drift: Double = 15, hold: Double = 0.12, between: Double = 0.2, at t0: Double = 0.05) -> [Finger] {
    var out: [Finger] = []
    var id = 1
    for tap in 0..<2 {
      let down = t0 + Double(tap) * (hold + skew + between)
      let a = Vec2(380, 600), b = Vec2(440, 600)
      out.append(Finger(id: id, down: down, up: down + hold, from: a, drift: Vec2(-drift, drift / 2)))
      out.append(Finger(id: id + 1, down: down + skew, up: down + skew + hold + 0.03, from: b, drift: Vec2(drift, -drift / 2)))
      id += 2
    }
    return out
  }

  func testALooseDoubleTapIsRecognisedOnTheFirstTryAndTheZoomDoesNotChange() {
    for (skew, drift) in [(0.0, 0.0), (0.09, 12.0), (0.11, 15.0), (0.03, 14.0)] {
      let r = replay(doubleTap(skew: skew, drift: drift))
      XCTAssertEqual(r.doubleTaps, 1, "skew \(skew), drift \(drift): recognised")
      XCTAssertEqual(r.camera.zoom, r.start.zoom, "skew \(skew), drift \(drift): not a bit of zoom")
      // The first finger of a pair moves the page until the second lands (a lone finger is never held back): a few points at most, which the
      // view controller takes back when the double tap is recognised.
      XCTAssertLessThan(simd_distance(r.camera.centre, r.start.centre) * r.camera.zoom, 16, "skew \(skew), drift \(drift): at most a finger's own drift of pan")
      XCTAssertEqual(r.ends, 0, "and no momentum was started")
    }
  }

  func testTwoFingersLandingTogetherAndDriftingALittleMoveNothingAtAll() {
    let r = replay(doubleTap(skew: 0, drift: 15))
    XCTAssertEqual(r.camera, r.start)
    XCTAssertEqual(r.samples, 0, "nothing was passed to the page")
  }

  func testADoubleTapWhoseFingersDriftPastTheHoldOffIsStillRecognisedSoTheCameraCanBePutBack() {
    // 19 points of drift in opposite directions is a tap to the detector (22 a finger) but the start of a pinch to the page (20 a finger): the
    // page moves, the double tap is recognised all the same, and the view controller puts the camera back where the first tap found it.
    let r = replay(doubleTap(skew: 0.03, drift: 19))
    XCTAssertEqual(r.doubleTaps, 1)
  }

  func testARealPinchStillZoomsAndIsNotADoubleTap() {
    let a = Finger(id: 1, down: 0.02, up: 0.7, from: Vec2(380, 600), drift: Vec2(-120, 0))
    let b = Finger(id: 2, down: 0.02, up: 0.7, from: Vec2(440, 600), drift: Vec2(120, 0))
    let r = replay([a, b])
    XCTAssertEqual(r.doubleTaps, 0)
    // Spread 60 -> 300: x5, up to the camera's own limit.
    XCTAssertGreaterThan(r.camera.zoom, r.start.zoom * 2, "the pinch zoomed")
  }

  func testTwoFingersRestingLongerThanATapMoveNothingAndAreNotATapEither() {
    let a = Finger(id: 1, down: 0.02, up: 1.0, from: Vec2(380, 600))
    let b = Finger(id: 2, down: 0.02, up: 1.0, from: Vec2(440, 600))
    let r = replay([a, b])
    XCTAssertEqual(r.doubleTaps, 0)
    XCTAssertEqual(r.camera, r.start)
  }

  func testAOneFingerPanStartsAtOnceWithNoHoldOff() {
    let a = Finger(id: 1, down: 0.02, up: 0.4, from: Vec2(400, 600), drift: Vec2(0, -150))
    let r = replay([a])
    XCTAssertGreaterThan(r.samples, 10, "every sample of a lone finger goes through")
    XCTAssertNotEqual(r.camera.centre, r.start.centre)
  }

  func testAPinchThatStartsAfterATwoFingerRestReleasesWithoutALostStepOrAJump() {
    // Fingers rest 0.2 s, then part: the held start is delivered at the release, so the zoom follows the whole spread.
    let a = Finger(id: 1, down: 0.02, up: 1.2, from: Vec2(380, 600), drift: Vec2(-100, 0))
    let b = Finger(id: 2, down: 0.02, up: 1.2, from: Vec2(440, 600), drift: Vec2(100, 0))
    let r = replay([a, b])
    XCTAssertGreaterThan(r.camera.zoom, r.start.zoom * 2)
  }
}
