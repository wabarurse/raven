import XCTest
import simd
@testable import InkCore

/// Real pinches replayed at 120 Hz through the finger recognizer's bookkeeping (`MovementTouchFilter`), the touch
/// arbiter and the movement controller, with the contact radii an iPad reports (steps of about 10.4 points: a
/// pinching thumb goes 20.8 -> 31.2 -> 41.6 as it presses). Each one runs three ways:
///  - step 2: every finger moves the page (no arbiter: what the owner found flawless),
///  - step 3 as shipped: one palm size (40) for every finger, so a pressing thumb dropped out of the pinch,
///  - now: the pinch's own palm size and the thumb-first rule.
/// The page point under the fingers' centroid at touch-down must stay under it, and the zoom must follow the spread.
final class PinchReplayTests: XCTestCase {
  let viewport = Vec2(834, 1194)
  static let hz = 120.0

  /// One finger of a replay: when it is down, where it is and how large its contact reads, by time.
  struct Finger {
    var id: Int
    var down: Double
    var up: Double
    var position: (Double) -> Vec2
    var radius: (Double) -> Double
  }

  /// Frames (at 120 Hz) of a pinch that do not zoom because two fingers are still a possible tap (`MovementTouchFilter.holdOffTravel`).
  static let holdOffFrames = 16

  enum Mode: String { case step2, step3, now }

  struct Result {
    var zoom: Double
    var largestError = 0.0
    var frames = 0
    /// Frames on which the fingers spread but the zoom did not change.
    var stuckFrames = 0
    var cancelled = 0
    var phase: MovementPhase = .idle
    var line: String { String(format: "zoom %.3f, worst anchor error %.1f pt, frozen-zoom frames %d of %d, cancels %d", zoom, largestError, stuckFrames, frames, cancelled) }
  }

  final class Driver: MovementTouchFilterDelegate {
    let controller: MovementController
    var cancels = 0
    init(_ c: MovementController) { controller = c }
    func movementTouchFilterDidBegin(_ filter: MovementTouchFilter) {}
    func movementTouchFilter(_ filter: MovementTouchFilter, didSample sample: TouchSample, at time: TimeInterval) { controller.touchesChanged(sample, at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didEndAt time: TimeInterval) { controller.touchesEnded(at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didCancelAt time: TimeInterval) {
      cancels += 1
      controller.touchesCancelled(at: time)
    }
  }

  func makeController() -> MovementController {
    let c = MovementController(layout: NotebookLayout(pages: (0..<5).map { _ in Page() }), viewport: viewport)
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom, viewport: viewport))
    return c
  }

  /// Replays `fingers` and measures, while every finger of the pinch is down (`from`..<`to`), how far the page point
  /// first under the centroid drifts from the real centroid of all fingers.
  func replay(_ fingers: [Finger], mode: Mode, measure from: Double, _ to: Double, arbiter given: TouchArbiter? = nil,
              pencil: [(down: Double, up: Double)] = []) -> Result {
    let c = makeController()
    let arbiter = given ?? (mode == .step3 ? TouchArbiter(pencilOnly: true, pinchPalmRadius: TouchArbiter.defaultPalmRadius) : TouchArbiter(pencilOnly: true))
    let filter = MovementTouchFilter(arbiter: arbiter)
    let driver = Driver(c)
    filter.delegate = driver
    var clock = 0.0
    filter.now = { clock }
    let end = fingers.map(\.up).max()! + 0.2
    var anchor: Vec2?
    var result = Result(zoom: c.camera.zoom)
    var previousSpread: Double?
    var previousZoom = c.camera.zoom
    var downSet: Set<Int> = []
    var penDown = false
    var frame = 0
    while clock <= end {
      let t = clock
      for p in pencil {
        if !penDown, t >= p.down, t < p.up { penDown = true; arbiter.pencilBegan(999, at: t) }
        if penDown, t >= p.up { penDown = false; arbiter.pencilEnded(999, at: t) }
      }
      let landing = fingers.filter { !downSet.contains($0.id) && t >= $0.down && t < $0.up }
      let lifting = fingers.filter { downSet.contains($0.id) && t >= $0.up }
      let staying = fingers.filter { downSet.contains($0.id) && t < $0.up }
      switch mode {
      case .step2:
        for f in landing { downSet.insert(f.id) }
        for f in lifting { downSet.remove(f.id) }
        let down = fingers.filter { downSet.contains($0.id) }
        if down.isEmpty {
          if !lifting.isEmpty { c.touchesEnded(at: t) }
        } else {
          c.touchesChanged(MovementTouchFilter.sample(down.map { $0.position(t) }), at: t)
        }
      case .step3, .now:
        for f in staying { filter.moved(f.id, to: f.position(t), majorRadius: f.radius(t)) }
        for f in landing {
          downSet.insert(f.id)
          filter.began(f.id, at: f.position(t), majorRadius: f.radius(t), time: t)
        }
        if !landing.isEmpty || !staying.isEmpty { filter.commit(at: t) }
        if !lifting.isEmpty {
          for f in lifting { downSet.remove(f.id) }
          filter.ended(lifting.map(\.id), at: t)
        }
      }
      if c.phase == .free { c.step(at: t) }

      let all = fingers.filter { t >= $0.down && t < $0.up }
      if t >= from, t < to, all.count >= 2 {
        let real = MovementTouchFilter.sample(all.map { $0.position(t) })
        if anchor == nil { anchor = c.camera.notebookPoint(fromView: real.centroid) }
        result.largestError = max(result.largestError, simd_length(c.camera.viewPoint(fromNotebook: anchor!) - real.centroid))
        if let s = previousSpread, abs(real.spread - s) > 0.05, abs(c.camera.zoom - previousZoom) < 1e-9 { result.stuckFrames += 1 }
        previousSpread = real.spread
        result.frames += 1
      }
      previousZoom = c.camera.zoom
      frame += 1
      clock = Double(frame) / Self.hz
    }
    result.zoom = c.camera.zoom
    result.cancelled = driver.cancels
    result.phase = c.phase
    return result
  }

  // MARK: Gestures

  /// Two fingers about `centre`, `d0` -> `d1` apart over `duration` from `start`, held still `rest` before lifting.
  func pinch(centre: Vec2 = Vec2(420, 600), d0: Double, d1: Double, start: Double = 0.02, duration: Double = 0.6, rest: Double = 0.15,
             thumbRadius: @escaping (Double) -> Double, indexRadius: @escaping (Double) -> Double = { _ in 20.8 },
             thumbDown: Double? = nil, indexDown: Double? = nil) -> [Finger] {
    let end = start + duration
    func half(_ t: Double) -> Double {
      let f = min(max((t - start) / duration, 0), 1)
      return (d0 + (d1 - d0) * f) / 2
    }
    let axis = simd_normalize(Vec2(0.6, -0.8))
    return [
      Finger(id: 1, down: thumbDown ?? 0, up: end + rest, position: { centre - axis * half($0) }, radius: thumbRadius),
      Finger(id: 2, down: indexDown ?? 0, up: end + rest, position: { centre + axis * half($0) }, radius: indexRadius),
    ]
  }

  /// A thumb pressing as the pinch goes on: a fingertip, then flat (31.2), then pressed (41.6) from `pressed` on.
  static func pressingThumb(start: Double = 0.02, pressed: Double = 0.25) -> (Double) -> Double {
    { t in t < start + 0.08 ? 20.8 : (t < pressed ? 31.2 : 41.6) }
  }

  func expectedZoom(_ c: MovementController, ratio: Double) -> Double { c.limits.clampZoom(c.limits.fitZoom * ratio) }

  private func report(_ name: String, _ results: [Mode: Result]) {
    for mode in [Mode.step2, .step3, .now] { print("[pinch replay] \(name) \(mode.rawValue): \(results[mode]!.line)") }
  }

  private func runAll(_ name: String, _ fingers: [Finger], measure from: Double, _ to: Double) -> [Mode: Result] {
    var out: [Mode: Result] = [:]
    for mode in [Mode.step2, .step3, .now] { out[mode] = replay(fingers, mode: mode, measure: from, to) }
    report(name, out)
    return out
  }

  // MARK: The regression

  /// Spread 200 -> 500 (zoom x2.5) with the thumb pressing to 41.6 a quarter of a second in.
  func testAPinchWhoseThumbPressesFlatZoomsAllTheWayAsInStep2() {
    let fingers = pinch(d0: 200, d1: 500, thumbRadius: Self.pressingThumb())
    let r = runAll("thumb presses mid-pinch (zoom in)", fingers, measure: 0.02, 0.62)
    let want = expectedZoom(makeController(), ratio: 2.5)
    XCTAssertEqual(r[.step2]!.zoom, want, accuracy: 0.002)
    XCTAssertLessThan(r[.step3]!.zoom, want * 0.8, "step 3 as shipped: the thumb drops out and the zoom stops")
    XCTAssertEqual(r[.now]!.zoom, r[.step2]!.zoom, accuracy: 1e-9, "now: frame for frame what step 2 did")
    XCTAssertEqual(r[.now]!.largestError, r[.step2]!.largestError, accuracy: 0.5, "the release applies the held travel in one step")
    XCTAssertLessThan(r[.now]!.largestError, 2, "the point under the fingers stays there (step 2's figure)")
    XCTAssertGreaterThan(r[.step3]!.largestError, 50)
    XCTAssertLessThanOrEqual(r[.now]!.stuckFrames, Self.holdOffFrames, "only the frames of the tap hold-off (20 points of travel) do not zoom")
    XCTAssertEqual(r[.now]!.cancelled, 0)
  }

  /// Zoom out (500 -> 200), the thumb pressing harder still (52) as it pinches in.
  func testAPinchInWithAThumbPressingTo52ZoomsOut() {
    let thumb: (Double) -> Double = { t in t < 0.1 ? 31.2 : (t < 0.3 ? 41.6 : 52.0) }
    let fingers = pinch(d0: 500, d1: 240, thumbRadius: thumb)
    let r = runAll("thumb to 52 (zoom out)", fingers, measure: 0.02, 0.62)
    XCTAssertGreaterThan(r[.step3]!.stuckFrames, r[.step3]!.frames / 2, "step 3 as shipped stops zooming out")
    XCTAssertEqual(r[.now]!.zoom, r[.step2]!.zoom, accuracy: 1e-9)
    XCTAssertEqual(r[.now]!.largestError, r[.step2]!.largestError, accuracy: 0.5, "the release applies the held travel in one step")
    XCTAssertLessThanOrEqual(r[.now]!.stuckFrames, Self.holdOffFrames, "only the frames of the tap hold-off (20 points of travel) do not zoom")
  }

  /// The thumb is already pressed (41.6) when it lands, 40 ms after the index.
  func testAThumbLandingPressedBesideTheIndexPinches() {
    let fingers = pinch(d0: 220, d1: 440, start: 0.06, thumbRadius: { _ in 41.6 }, thumbDown: 0.04, indexDown: 0)
    let r = runAll("thumb lands pressed", fingers, measure: 0.06, 0.66)
    XCTAssertEqual(r[.step3]!.stuckFrames, r[.step3]!.frames - 1, "step 3 as shipped: the thumb is a palm, no frame zooms")
    XCTAssertEqual(r[.now]!.zoom, r[.step2]!.zoom, accuracy: 1e-9)
    XCTAssertLessThanOrEqual(r[.now]!.stuckFrames, Self.holdOffFrames, "only the frames of the tap hold-off (20 points of travel) do not zoom")
  }

  /// Thumb first: it presses flat (41.6) before the index lands 80 ms later; the two are a pinch.
  func testThumbFirstPressedThenTheIndexIsAPinch() {
    let fingers = pinch(d0: 220, d1: 440, start: 0.1, thumbRadius: { t in t < 0.04 ? 31.2 : 41.6 }, thumbDown: 0, indexDown: 0.08)
    let r = runAll("thumb first, pressed before the index", fingers, measure: 0.1, 0.7)
    XCTAssertEqual(r[.step3]!.stuckFrames, r[.step3]!.frames - 1, "step 3 as shipped: only the index moves (a pan)")
    XCTAssertEqual(r[.now]!.zoom, r[.step2]!.zoom, accuracy: 1e-6)
    XCTAssertLessThan(r[.now]!.largestError, 2)
    XCTAssertLessThanOrEqual(r[.now]!.stuckFrames, Self.holdOffFrames, "only the frames of the tap hold-off (20 points of travel) do not zoom")
  }

  /// After a pinch the index lifts and the pressed thumb goes on panning, as in step 2 (the camera follows it 1:1).
  func testThePressedThumbLeftAfterAPinchGoesOnPanning() {
    var fingers = pinch(d0: 200, d1: 400, thumbRadius: Self.pressingThumb())
    fingers[1].up = 0.7
    let thumbAt = fingers[0].position
    fingers[0].up = 1.3
    fingers[0].position = { t in t < 0.7 ? thumbAt(t) : thumbAt(0.7) + Vec2(0, 300 * min((t - 0.7) / 0.5, 1)) }
    fingers[0].radius = { _ in 41.6 }
    let r2 = replay(fingers, mode: .step2, measure: 0, 0)
    let rNow = replay(fingers, mode: .now, measure: 0, 0)
    let r3 = replay(fingers, mode: .step3, measure: 0, 0)
    print("[pinch replay] thumb pans after the pinch: step2 zoom \(r2.zoom) cancels \(r2.cancelled); step3 cancels \(r3.cancelled); now cancels \(rNow.cancelled)")
    XCTAssertEqual(rNow.cancelled, 0)
    XCTAssertEqual(rNow.zoom, r2.zoom, accuracy: 1e-9)
  }

  // MARK: Palm rejection still holds

  /// A palm landing while the Pencil writes never moves the page, whatever its size; a palm already down stops when the Pencil lands.
  func testAPalmWithThePencilNeverMovesThePage() {
    let palm = Finger(id: 7, down: 0.2, up: 1.0, position: { t in Vec2(500, 800) + Vec2(0, 80 * t) }, radius: { _ in 31.2 })
    let second = Finger(id: 8, down: 0.3, up: 1.0, position: { t in Vec2(560, 860) + Vec2(30 * t, 80 * t) }, radius: { _ in 41.6 })
    let a = TouchArbiter(pencilOnly: true)
    let before = makeController().camera
    let r = replay([palm, second], mode: .now, measure: 0, 0, arbiter: a, pencil: [(0.1, 0.9)])
    XCTAssertEqual(r.zoom, before.zoom, accuracy: 1e-12)
    XCTAssertEqual(a.statistics.revived, 0)

    // A palm already down (resting before the Pencil) when it lands: it pans until then and is stopped, no momentum.
    let early = Finger(id: 9, down: 0, up: 1.0, position: { t in Vec2(500, 800) + Vec2(0, 200 * t) }, radius: { _ in 31.2 })
    let b = TouchArbiter(pencilOnly: true)
    let r2 = replay([early], mode: .now, measure: 0, 0, arbiter: b, pencil: [(0.05, 0.9)])
    XCTAssertEqual(r2.cancelled, 1)
    XCTAssertEqual(r2.phase, .idle)
  }

  /// Fingers that land in the grace after the Pencil lift stay ignored, and never pair into a pinch with a later finger.
  func testAFingerInTheGraceIsNeverRevived() {
    let a = TouchArbiter(pencilOnly: true, grace: 0.4)
    a.pencilBegan(99, at: 0)
    a.pencilEnded(99, at: 1)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 20.8, at: 1.2), .ignored)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 20.8, at: 1.6), .movement)
    XCTAssertEqual(a.role(of: 1), .ignored)
  }
}

/// Step 5: with the lasso in hand a lone finger on the selection is the lasso's (`stylusClaim`); the pinch fix must hold there too.
final class PinchOnASelectionReplayTests: XCTestCase {
  /// The thumb lands on the selection (the lasso claims it), presses flat, then the index lands: a pinch, frame for frame as step 2.
  func testAPinchStartingOnTheSelectionWithAPressingThumbZoomsAsInStep2() {
    let t = PinchReplayTests()
    let fingers = t.pinch(d0: 220, d1: 440, start: 0.1, thumbRadius: { s in s < 0.04 ? 31.2 : 41.6 }, thumbDown: 0, indexDown: 0.08)
    let claimed = TouchArbiter(pencilOnly: true)
    claimed.stylusClaim = { _, _ in true }
    let r2 = t.replay(fingers, mode: .step2, measure: 0.1, 0.7)
    let now = t.replay(fingers, mode: .now, measure: 0.1, 0.7, arbiter: claimed)
    print("[pinch replay] on the selection: step2 \(r2.line); now \(now.line)")
    XCTAssertEqual(now.zoom, r2.zoom, accuracy: 1e-6)
    XCTAssertLessThan(now.largestError, 2)
    XCTAssertLessThanOrEqual(now.stuckFrames, PinchReplayTests.holdOffFrames, "only the frames of the tap hold-off do not zoom")
    XCTAssertEqual(now.cancelled, 0)
  }

  /// A fingertip alone on the selection is the lasso's; one landing pressed (45) is a palm, as everywhere in step 3, and a second
  /// finger makes the two a pinch.
  func testALoneFingerOnTheSelectionFollowsStep3sPalmRule() {
    let a = TouchArbiter(pencilOnly: true)
    a.stylusClaim = { _, _ in true }
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 20.8, at: 1, position: .zero), .stylus)
    a.fingerEnded(1)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 45, at: 2, position: .zero), .ignored)
    XCTAssertEqual(a.fingerBegan(3, majorRadius: 20.8, at: 2.05, position: .zero), .movement)
    XCTAssertEqual(a.role(of: 2), .movement, "the pressed thumb joins the pinch (rule 3)")
  }
}
