import XCTest
import simd
@testable import InkCore

/// Review measurements (printed, loosely bounded): how soon a pinch, a two-finger pan and a one-finger pan move the page after the fingers
/// start to move, through the real filter, arbiter and movement controller at 120 Hz; and when a two-finger double tap is recognised.
final class ReviewLatencyTests: XCTestCase {
  let viewport = Vec2(834, 1194)
  static let hz = 120.0

  final class Driver: MovementTouchFilterDelegate {
    let controller: MovementController
    init(_ c: MovementController) { controller = c }
    func movementTouchFilterDidBegin(_ filter: MovementTouchFilter) {}
    func movementTouchFilter(_ filter: MovementTouchFilter, didSample sample: TouchSample, at time: TimeInterval) { controller.touchesChanged(sample, at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didEndAt time: TimeInterval) { controller.touchesEnded(at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didCancelAt time: TimeInterval) { controller.touchesCancelled(at: time) }
  }

  /// Fingers: id -> position at t (nil: not down). Returns the time after `motionStart` of the first frame whose camera differs from the
  /// starting one, and the largest one-frame camera jump (view points of the page point under the first centroid) in the first 0.5 s.
  func firstResponse(_ fingers: [Int: (Double) -> Vec2?], motionStart: Double, end: Double) -> (ms: Double?, jump: Double) {
    let c = MovementController(layout: NotebookLayout(pages: (0..<5).map { _ in Page() }), viewport: viewport)
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom, viewport: viewport))
    let start = c.camera
    let filter = MovementTouchFilter(arbiter: TouchArbiter(pencilOnly: true))
    let driver = Driver(c)
    filter.delegate = driver
    var clock = 0.0
    filter.now = { clock }
    var down: Set<Int> = []
    var first: Double?
    var jump = 0.0
    var previous = c.camera
    let probe = Vec2(420, 600)
    var frame = 0
    while clock <= end {
      let t = clock
      var landing: [Int] = [], lifting: [Int] = [], staying: [Int] = []
      for (id, at) in fingers {
        let p = at(t)
        if p != nil, !down.contains(id) { landing.append(id) } else if p == nil, down.contains(id) { lifting.append(id) } else if p != nil { staying.append(id) }
      }
      for id in staying { filter.moved(id, to: fingers[id]!(t)!, majorRadius: 20.8) }
      for id in landing { down.insert(id); filter.began(id, at: fingers[id]!(t)!, majorRadius: 20.8, time: t) }
      if !landing.isEmpty || !staying.isEmpty { filter.commit(at: t) }
      if !lifting.isEmpty { for id in lifting { down.remove(id) }; filter.ended(lifting, at: t) }
      if c.phase == .free { c.step(at: t) }
      if first == nil, c.camera != start { first = (t - motionStart) * 1000 }
      if t < motionStart + 0.5 {
        let a = previous.viewPoint(fromNotebook: start.notebookPoint(fromView: probe)), b = c.camera.viewPoint(fromNotebook: start.notebookPoint(fromView: probe))
        jump = max(jump, simd_length(b - a))
      }
      previous = c.camera
      frame += 1
      clock = Double(frame) / Self.hz
    }
    return (first, jump)
  }

  func testFirstResponseOfAPinchAPanAndAOneFingerPan() {
    let centre = Vec2(420, 600), axis = simd_normalize(Vec2(0.6, -0.8))
    var lines: [String] = []
    for speed in [60.0, 200.0, 600.0] {   // view points a second, each finger
      let s0 = 0.05
      func half(_ t: Double) -> Double { 70 + max(0, t - s0) * speed }
      let pinch: [Int: (Double) -> Vec2?] = [
        1: { t in t < 0.9 ? centre - axis * half(t) : nil },
        2: { t in t < 0.9 ? centre + axis * half(t) : nil },
      ]
      let p = firstResponse(pinch, motionStart: s0, end: 1.1)
      let pan: [Int: (Double) -> Vec2?] = [
        1: { t in t < 0.9 ? centre - axis * 70 + Vec2(0, max(0, t - s0) * speed) : nil },
        2: { t in t < 0.9 ? centre + axis * 70 + Vec2(0, max(0, t - s0) * speed) : nil },
      ]
      let q = firstResponse(pan, motionStart: s0, end: 1.1)
      let one: [Int: (Double) -> Vec2?] = [1: { t in t < 0.9 ? centre + Vec2(0, max(0, t - s0) * speed) : nil }]
      let o = firstResponse(one, motionStart: s0, end: 1.1)
      func f(_ r: (ms: Double?, jump: Double)) -> String { String(format: "%@ ms (largest one-frame jump %.1f pt)", r.ms.map { String(format: "%.1f", $0) } ?? "never", r.jump) }
      lines.append("[review latency] \(Int(speed)) pt/s: pinch \(f(p)); two-finger pan \(f(q)); one-finger pan \(f(o))")
    }
    lines.forEach { print($0) }
  }

  func testWhenATwoFingerDoubleTapIsRecognised() {
    let d = TwoFingerDoubleTap()
    var at: Double?
    let taps: [(Double, Double)] = [(0.0, 0.08), (0.25, 0.33)]
    for (k, (down, up)) in taps.enumerated() {
      d.began(10 * k + 1, at: Vec2(400, 600), radius: 20, pencilDown: false, time: down)
      d.began(10 * k + 2, at: Vec2(480, 600), radius: 20, pencilDown: false, time: down + 0.02)
      if d.ended(10 * k + 1, time: up) { at = up }
      if d.ended(10 * k + 2, time: up + 0.01) { at = up + 0.01 }
    }
    print("[review latency] double tap recognised at \(at.map { String(format: "%.0f ms", $0 * 1000) } ?? "never") (second tap: first lift 330 ms, second 340 ms)")
    XCTAssertNotNil(at)
  }

  // MARK: The view controller's double-tap path, replayed (filter + controller + detector + camera memory, as NotebookViewController wires them)

  struct Rig {
    let c: MovementController
    let filter: MovementTouchFilter
    let detector = TwoFingerDoubleTap()
    var memory = GestureCameraMemory()
    var undos = 0
  }

  final class MemoDriver: MovementTouchFilterDelegate {
    let controller: MovementController
    var onBegin: () -> Void = {}
    init(_ c: MovementController) { controller = c }
    func movementTouchFilterDidBegin(_ filter: MovementTouchFilter) { onBegin() }
    func movementTouchFilter(_ filter: MovementTouchFilter, didSample sample: TouchSample, at time: TimeInterval) { controller.touchesChanged(sample, at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didEndAt time: TimeInterval) { controller.touchesEnded(at: time) }
    func movementTouchFilter(_ filter: MovementTouchFilter, didCancelAt time: TimeInterval) { controller.touchesCancelled(at: time) }
  }

  /// Plays two-finger groups: each finger (id, down, up, position(t)). Returns the controller, the starting camera, undo count, and the camera
  /// right after the undo (nil: no undo).
  func play(_ fingers: [(id: Int, down: Double, up: Double, at: (Double) -> Vec2)], end: Double) -> (c: MovementController, start: Camera, undos: Int, atUndo: Camera?) {
    let c = MovementController(layout: NotebookLayout(pages: (0..<5).map { _ in Page() }), viewport: viewport)
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom, viewport: viewport))
    let start = c.camera
    let filter = MovementTouchFilter(arbiter: TouchArbiter(pencilOnly: true))
    let driver = MemoDriver(c)
    filter.delegate = driver
    var clock = 0.0
    filter.now = { clock }
    var memory = GestureCameraMemory()
    let detector = TwoFingerDoubleTap()
    detector.onGroupBegan = { memory.began(camera: c.camera, at: clock) }   // as NotebookViewController wires it
    var undos = 0
    var atUndo: Camera?
    var down: Set<Int> = []
    var frame = 0
    while clock <= end {
      let t = clock
      let landing = fingers.filter { !down.contains($0.id) && t >= $0.down && t < $0.up }
      let lifting = fingers.filter { down.contains($0.id) && t >= $0.up }
      let staying = fingers.filter { down.contains($0.id) && t < $0.up }
      for f in staying { filter.moved(f.id, to: f.at(t), majorRadius: 20.8); detector.moved(f.id, to: f.at(t), radius: 20.8) }
      for f in landing {
        down.insert(f.id)
        filter.began(f.id, at: f.at(t), majorRadius: 20.8, time: t)
        detector.began(f.id, at: f.at(t), radius: 20.8, pencilDown: false, time: t)
      }
      if !landing.isEmpty || !staying.isEmpty { filter.commit(at: t) }
      for f in lifting {
        down.remove(f.id)
        filter.ended([f.id], at: t)
        if detector.ended(f.id, time: t) {
          filter.suppressUntilIdle(at: t)
          if let cam = memory.restorable(at: t) { c.jump(to: cam) }
          undos += 1
          atUndo = c.camera
        }
      }
      if c.phase == .free { c.step(at: t) }
      frame += 1
      clock = Double(frame) / Self.hz
    }
    return (c, start, undos, atUndo)
  }

  /// A tap of two fingers that spread `flinch` points each (a little zoom) between `t0` and `t0 + 0.09`.
  func flinchTap(ids: (Int, Int), t0: Double, flinch: Double, after: Double? = nil, afterMove: Vec2 = .zero) -> [(id: Int, down: Double, up: Double, at: (Double) -> Vec2)] {
    let a = Vec2(380, 600), b = Vec2(470, 600)
    func f(_ t: Double) -> Double { min(max((t - t0) / 0.07, 0), 1) * flinch }
    let upA = t0 + 0.09, upB = after ?? (t0 + 0.1)
    return [
      (ids.0, t0, upA, { t in a - Vec2(f(t), 0) }),
      (ids.1, t0 + 0.02, upB, { t in b + Vec2(f(t), 0) + (t > upA ? afterMove * min((t - upA) / 0.2, 1) : .zero) }),
    ]
  }

  func testADoubleTapWithAZoomFlinchEndsExactlyAtTheOldCameraAndAFingerLeftDownMovesNothing() {
    // Second tap: one finger lifts at 0.39 (the undo), the other stays down until 0.9 and drags 60 points.
    let fingers = flinchTap(ids: (1, 2), t0: 0, flinch: 6) + flinchTap(ids: (3, 4), t0: 0.3, flinch: 6, after: 0.9, afterMove: Vec2(0, 60))
    let r = play(fingers, end: 1.2)
    XCTAssertEqual(r.undos, 1, "recognised once")
    XCTAssertEqual(r.atUndo?.zoom ?? 0, r.start.zoom, accuracy: 1e-12, "the flinch's zoom is gone")
    XCTAssertEqual(simd_distance(r.atUndo?.centre ?? .zero, r.start.centre), 0, accuracy: 1e-9)
    XCTAssertEqual(r.c.camera.zoom, r.start.zoom, accuracy: 1e-12, "and stays gone")
    XCTAssertEqual(simd_distance(r.c.camera.centre, r.start.centre), 0, accuracy: 1e-9, "the finger left down after the undo moved nothing")
    print("[review double tap] flinch 6 pt a finger: camera after the undo = start (zoom \(r.c.camera.zoom) vs \(r.start.zoom)); finger left down dragging 60 pt moved \(simd_distance(r.c.camera.centre, r.start.centre)) units")
  }

  func testARealPinchRightAfterASingleTwoFingerTapIsNotReverted() {
    let centre = Vec2(425, 600)
    let tap = flinchTap(ids: (1, 2), t0: 0, flinch: 2)
    // 0.15 s after the tap: a pinch from 90 to 260 points apart over 0.4 s.
    func half(_ t: Double) -> Double { 45 + min(max((t - 0.25) / 0.4, 0), 1) * 85 }
    let pinch: [(id: Int, down: Double, up: Double, at: (Double) -> Vec2)] = [
      (5, 0.25, 0.8, { t in centre - Vec2(half(t), 0) }),
      (6, 0.26, 0.8, { t in centre + Vec2(half(t), 0) }),
    ]
    let r = play(tap + pinch, end: 1.4)
    XCTAssertEqual(r.undos, 0, "a pinch is not the second tap")
    XCTAssertGreaterThan(r.c.camera.zoom, r.start.zoom * 2.5, "the pinch's zoom stays")
    print("[review double tap] tap then pinch: undos \(r.undos), zoom \(r.start.zoom) -> \(r.c.camera.zoom)")
  }

  /// The owner's case: write, then double tap at once, with the writing palm still resting (it landed while the Pencil was down).
  func testADoubleTapRightAfterThePencilLiftsWithThePalmStillDownIsRecognisedAtOnce() {
    let d = TwoFingerDoubleTap()
    d.began(99, at: Vec2(600, 900), radius: 55, pencilDown: true, time: 0)        // the palm, while writing
    d.began(98, at: Vec2(560, 860), radius: 14, pencilDown: true, time: 0.2)      // a knuckle, while writing
    // The Pencil lifts at 1.0; 30 ms later two fingers tap twice; palm and knuckle stay down throughout.
    var at: Double?
    for (k, t0) in [1.03, 1.25].enumerated() {
      d.began(10 * k + 1, at: Vec2(300, 400), radius: 18, pencilDown: false, time: t0)
      d.began(10 * k + 2, at: Vec2(380, 400), radius: 18, pencilDown: false, time: t0 + 0.03)
      if d.ended(10 * k + 1, time: t0 + 0.09) { at = t0 + 0.09 }
      if d.ended(10 * k + 2, time: t0 + 0.1) { at = t0 + 0.1 }
    }
    XCTAssertEqual(at ?? 0, 1.34, accuracy: 1e-9, "recognised at the second tap's first lift, 340 ms after the Pencil lifted")
  }

  func testAFingerThatRestedLongerThanATapDoesNotSpoilTheDoubleTapButAPinchIsStillNotOne() {
    let d = TwoFingerDoubleTap()
    d.began(7, at: Vec2(40, 800), radius: 16, pencilDown: false, time: 0)   // a thumb holding the iPad, never lifted
    var at: Double?
    for (k, t0) in [1.0, 1.2].enumerated() {
      d.began(10 * k + 1, at: Vec2(300, 400), radius: 18, pencilDown: false, time: t0)
      d.began(10 * k + 2, at: Vec2(380, 400), radius: 18, pencilDown: false, time: t0 + 0.02)
      if d.ended(10 * k + 1, time: t0 + 0.08) { at = t0 + 0.08 }
      if d.ended(10 * k + 2, time: t0 + 0.09) { at = t0 + 0.09 }
    }
    XCTAssertNotNil(at, "a resting thumb is not a third finger")
    // A pinch right after a Pencil lift (no grace in the detector): its fingers travel, so it is not a tap.
    let e = TwoFingerDoubleTap()
    var fired = false
    for (k, t0) in [0.0, 0.25].enumerated() {
      e.began(10 * k + 1, at: Vec2(300, 400), radius: 18, pencilDown: false, time: t0)
      e.began(10 * k + 2, at: Vec2(380, 400), radius: 18, pencilDown: false, time: t0 + 0.02)
      e.moved(10 * k + 1, to: Vec2(270, 400), radius: 18)
      if e.ended(10 * k + 1, time: t0 + 0.12) || e.ended(10 * k + 2, time: t0 + 0.13) { fired = true }
    }
    XCTAssertFalse(fired, "a pinch is never a tap, however soon after the Pencil")
  }
}
