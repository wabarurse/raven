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
    var memory = GestureCameraMemory()
    var samples = 0
    var cancels = 0
    var ends = 0
    init(_ c: MovementController) { controller = c }
    func movementTouchFilterDidBegin(_ filter: MovementTouchFilter) {}
    var now = 0.0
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

  func replay(_ fingers: [Finger], pencilOnly: Bool = true, pencil: [(down: Double, up: Double)] = []) -> Outcome {
    let c = MovementController(layout: NotebookLayout(pages: (0..<5).map { _ in Page() }), viewport: viewport)
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom * 1.5, viewport: viewport))
    let start = c.camera
    let arbiter = TouchArbiter(pencilOnly: pencilOnly)
    let filter = MovementTouchFilter(arbiter: arbiter)
    let driver = Driver(c)
    filter.delegate = driver
    let detector = TwoFingerDoubleTap()
    detector.onGroupBegan = { [unowned c] in driver.memory.began(camera: c.camera, at: driver.now) }
    var clock = 0.0
    filter.now = { clock }
    driver.now = 0
    var down: Set<Int> = []
    var penDown = false
    var outcome = Outcome(camera: c.camera, start: start)
    let end = fingers.map(\.up).max()! + 0.3
    var frame = 0
    while clock <= end {
      let t = clock
      driver.now = t
      for p in pencil {
        if !penDown, t >= p.down, t < p.up { penDown = true; arbiter.pencilBegan(999, at: t) }
        if penDown, t >= p.up { penDown = false; arbiter.pencilEnded(999, at: t) }
      }
      let landing = fingers.filter { !down.contains($0.id) && t >= $0.down && t < $0.up }
      let lifting = fingers.filter { down.contains($0.id) && t >= $0.up }
      let staying = fingers.filter { down.contains($0.id) && t < $0.up }
      for f in staying { filter.moved(f.id, to: f.position(t), majorRadius: f.radius); detector.moved(f.id, to: f.position(t), radius: f.radius) }
      for f in landing {
        down.insert(f.id)
        filter.began(f.id, at: f.position(t), majorRadius: f.radius, time: t)
        detector.began(f.id, at: f.position(t), radius: f.radius, pencilDown: arbiter.isPencilDown, time: t)
      }
      if !landing.isEmpty || !staying.isEmpty { filter.commit(at: t) }
      if !lifting.isEmpty {
        for f in lifting { down.remove(f.id) }
        filter.ended(lifting.map(\.id), at: t)
        for f in lifting where detector.ended(f.id, time: t) {
          // What the view controller does: the page settles, the fingers still down move nothing, the camera goes back where the first tap found it.
          outcome.doubleTaps += 1
          filter.suppressUntilIdle(at: t)
          if let camera = driver.memory.restorable(at: t) { c.jump(to: camera) }
        }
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

  func testALooseDoubleTapIsRecognisedOnTheFirstTryAndLeavesTheCameraExactlyWhereItWas() {
    for (skew, drift) in [(0.0, 0.0), (0.09, 12.0), (0.11, 15.0), (0.03, 14.0), (0.03, 19.0)] {
      let r = replay(doubleTap(skew: skew, drift: drift))
      XCTAssertEqual(r.doubleTaps, 1, "skew \(skew), drift \(drift): recognised")
      XCTAssertEqual(r.camera, r.start, "skew \(skew), drift \(drift): the camera is back where the first tap found it (no zoom, no pan)")
    }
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

  // MARK: Write, then double tap

  /// The owner's report (real Pencil, iPad): "right after I write it doesn't undo instantly, maybe because of my palm". The Pencil writes from 0 to
  /// 0.6 s with the palm (a large contact, 40-70 points) resting from 0.05 s on and still down while the fingers tap `after` seconds later. The
  /// first version threw away taps within the arbiter's 0.4 s grace of the Pencil and counted the palm as a third finger.
  func writeThenDoubleTap(after: Double, palmRadius: Double?, palmLifts: Double? = nil) -> Outcome {
    var fingers = doubleTap(skew: 0.04, drift: 6, at: 0.6 + after)
    if let radius = palmRadius { fingers.append(Finger(id: 99, down: 0.05, up: palmLifts ?? 5.0, from: Vec2(560, 700), radius: radius)) }
    return replay(fingers, pencil: [(0.0, 0.6)])
  }

  func testADoubleTapRightAfterWritingIsRecognisedAtAnyDelayWithoutAndWithAPalmResting() {
    for after in [0.0, 0.05, 0.15, 0.3, 0.45, 0.8] {
      for palm in [nil, 40.0, 55.0, 70.0] as [Double?] {
        let r = writeThenDoubleTap(after: after, palmRadius: palm)
        XCTAssertEqual(r.doubleTaps, 1, "\(Int(after * 1000)) ms after the Pencil lifted, palm \(palm.map { String(Int($0)) } ?? "none"): recognised")
        XCTAssertEqual(r.camera, r.start, "and the camera is where it was")
      }
    }
  }

  func testAPalmThatLiftsBetweenTheTapsOrLandsBesideTheFingersDoesNotBreakIt() {
    var fingers = doubleTap(skew: 0.03, drift: 5, at: 0.1)
    fingers.append(Finger(id: 99, down: 0.0, up: 0.25, from: Vec2(560, 700), radius: 62))            // a palm lifting between the taps
    fingers.append(Finger(id: 98, down: 0.12, up: 3.0, from: Vec2(200, 900), radius: 48))            // a palm landing with the fingers
    let r = replay(fingers)
    XCTAssertEqual(r.doubleTaps, 1)
  }

  func testAKnuckleOfTheHoldingHandRestingLongerThanATapIsNotAThirdFinger() {
    var fingers = doubleTap(skew: 0.03, drift: 5, at: 1.0)
    fingers.append(Finger(id: 97, down: 0.0, up: 4.0, from: Vec2(100, 1000), radius: 22))            // a small contact that has been there for a second
    let r = replay(fingers)
    XCTAssertEqual(r.doubleTaps, 1)
  }

  func testTheFingersOfAPinchRightAfterWritingStillDoNotZoomUnderTheArbitersGraceAndAreNotATap() {
    // The pinch protection is the arbiter's and stays: fingers that land within the grace move nothing (and are not a double tap either).
    let a = Finger(id: 1, down: 0.7, up: 1.3, from: Vec2(380, 600), drift: Vec2(-120, 0))
    let b = Finger(id: 2, down: 0.7, up: 1.3, from: Vec2(440, 600), drift: Vec2(120, 0))
    let r = replay([a, b], pencil: [(0.0, 0.6)])
    XCTAssertEqual(r.doubleTaps, 0)
    XCTAssertEqual(r.camera, r.start, "held by the Pencil's grace: no zoom")
  }
}
