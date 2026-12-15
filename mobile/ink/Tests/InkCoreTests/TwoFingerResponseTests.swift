import XCTest
import simd
@testable import InkCore

/// How soon the page answers two fingers: from the instant the fingers start to move to the first frame in which the camera has changed,
/// replayed at 120 Hz through the filter and the movement controller. The two-finger tap's dead zone must cost a pinch or a pan only a few
/// milliseconds (the first version held a touch back for 0.35 s or 20 points and read as slow on the iPad).
final class TwoFingerResponseTests: XCTestCase {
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

  enum Gesture { case pinch(speed: Double), pan(speed: Double), onePan(speed: Double) }

  struct Response {
    /// Milliseconds from the fingers' first movement to the first frame in which the camera changed visibly (zoom by 0.2 %, or the centre by half a point).
    var firstMs: Double
    /// The largest one-frame change of the camera over the same frame's change of the fingers (log spread, or centroid points): the page follows the
    /// fingers 1:1, so this stays near 1; a jump (what a held-back touch does at its release) is a lot more.
    var jump: Double
  }

  func response(_ gesture: Gesture) -> Response {
    let c = MovementController(layout: NotebookLayout(pages: (0..<5).map { _ in Page() }), viewport: viewport)
    c.jump(to: Camera(centre: Vec2(306, 2000), zoom: c.limits.fitZoom * 1.5, viewport: viewport))
    let start = c.camera
    let arbiter = TouchArbiter(pencilOnly: true)
    let filter = MovementTouchFilter(arbiter: arbiter)
    let driver = Driver(c)
    filter.delegate = driver
    var clock = 0.0
    filter.now = { clock }
    let moveStart = 0.1
    let a0 = Vec2(380, 600), b0 = Vec2(440, 600), one0 = Vec2(400, 600)
    func positions(_ t: Double) -> (Vec2, Vec2) {
      let d = max(t - moveStart, 0)
      switch gesture {
      case .pinch(let v): return (a0 + Vec2(-v * d, 0), b0 + Vec2(v * d, 0))
      case .pan(let v): return (a0 + Vec2(0, -v * d), b0 + Vec2(0, -v * d))
      case .onePan(let v): return (one0 + Vec2(0, -v * d), .zero)
      }
    }
    var frame = 0
    var down = false
    var first: Double?
    var ratios: [Double] = []
    var previous = c.camera
    var previousFingers = positions(0)
    while clock < 0.5 {
      let t = clock
      let (a, b) = positions(t)
      if !down {
        down = true
        filter.began(1, at: a, majorRadius: 20.8, time: t)
        if case .onePan = gesture {} else { filter.began(2, at: b, majorRadius: 20.8, time: t) }
      } else {
        filter.moved(1, to: a, majorRadius: 20.8)
        if case .onePan = gesture {} else { filter.moved(2, to: b, majorRadius: 20.8) }
      }
      filter.commit(at: t)
      let changed = abs(c.camera.zoom / start.zoom - 1) > 0.002 || simd_distance(c.camera.centre, start.centre) * start.zoom > 0.5
      if changed, t > moveStart, first == nil { first = (t - moveStart) * 1000 }
      let fingers = positions(t)
      if t > moveStart {
        switch gesture {
        case .pinch:
          let was = simd_distance(previousFingers.0, previousFingers.1), now = simd_distance(fingers.0, fingers.1)
          let fingerStep = abs(log(now / was)), cameraStep = abs(log(c.camera.zoom / previous.zoom))
          if fingerStep > 1e-6 { ratios.append(cameraStep / fingerStep) }
        case .pan, .onePan:
          let fingerStep = simd_distance(previousFingers.0, fingers.0)
          let cameraStep = simd_distance(c.camera.centre, previous.centre) * c.camera.zoom
          if fingerStep > 1e-6 { ratios.append(cameraStep / fingerStep) }
        }
      }
      previous = c.camera
      previousFingers = fingers
      frame += 1
      clock = Double(frame) / Self.hz
    }
    return Response(firstMs: first ?? .infinity, jump: ratios.max() ?? 1)
  }

  /// The page answers the very first frame of a pinch or a pan (one frame at 120 Hz, 8.3 ms) at every speed, with no jump: the reviewer measured
  /// ee87bfb9 at 8.3 ms and the first two-finger-tap version at 42-308 ms with an 18-25 point jump at release.
  func testPinchesAndPansAnswerOnTheFirstFrameAtEverySpeedWithNoJump() {
    let gestures: [(String, Gesture)] = [
      ("pinch 30 pt/s a finger", .pinch(speed: 30)), ("pinch 120", .pinch(speed: 120)), ("pinch 300", .pinch(speed: 300)), ("pinch 600", .pinch(speed: 600)),
      ("two-finger pan 60", .pan(speed: 60)), ("two-finger pan 200", .pan(speed: 200)), ("two-finger pan 600", .pan(speed: 600)), ("one-finger pan 100", .onePan(speed: 100)),
    ]
    var lines: [String] = []
    for (name, g) in gestures {
      let r = response(g)
      lines.append(String(format: "%@: first response %.1f ms, largest camera step / finger step %.2f", name, r.firstMs, r.jump))
      XCTAssertLessThanOrEqual(r.firstMs, 17, "\(name): the page moves within two frames")
      XCTAssertLessThan(r.jump, 1.3, "\(name): no jump")
    }
    print("[two-finger response]\n" + lines.joined(separator: "\n"))
  }
}
