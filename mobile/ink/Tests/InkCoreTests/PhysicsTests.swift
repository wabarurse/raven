import XCTest
import simd
@testable import InkCore

final class PhysicsTests: XCTestCase {
  func testRubberBandIsBoundedMonotoneAndShorterThanTheFinger() {
    var last = 0.0
    for x in stride(from: 1.0, through: 5000, by: 50) {
      let d = RubberBand.displayed(x, limit: 1000)
      XCTAssertGreaterThan(d, last)
      XCTAssertLessThan(d, 1000)
      XCTAssertLessThan(d, x)
      last = d
    }
    XCTAssertEqual(RubberBand.displayed(-300, limit: 1000), -RubberBand.displayed(300, limit: 1000))
    // The iOS formula with the tuned slope, one value: x=300, limit=1000 -> (1 - 1/(0.12+1)) * 1000.
    XCTAssertEqual(MovementTuning.rubberBandStiffness, 0.4)
    XCTAssertEqual(RubberBand.displayed(300, limit: 1000), (1 - 1 / 1.12) * 1000, accuracy: 1e-9)
  }

  func testRubberBandInverse() {
    for x in [-800.0, -50, 10, 300, 2000] {
      let shown = RubberBand.displayed(x, limit: 900)
      XCTAssertEqual(RubberBand.finger(forDisplayed: shown, limit: 900), x, accuracy: 1e-6)
    }
    let range = Interval(0, 100)
    for raw in [-200.0, -1, 50, 130, 900] {
      let shown = RubberBand.apply(raw, in: range, scale: 2, limit: 800)
      XCTAssertEqual(RubberBand.remove(shown, in: range, scale: 2, limit: 800), raw, accuracy: 1e-6)
    }
  }

  func testDecayTravelMatchesClosedForm() {
    var position = 0.0, v = 2000.0
    for _ in 0..<2000 {
      let r = Decay.advance(velocity: v, dt: 1.0 / 120)
      position += r.delta
      v = r.velocity
    }
    XCTAssertEqual(position, Decay.travel(velocity: 2000), accuracy: 1e-3)
    // 0.998 per millisecond: after 1 s the velocity is 0.998^1000 of the start.
    XCTAssertEqual(Decay.advance(velocity: 100, dt: 1).velocity, 100 * pow(0.998, 1000), accuracy: 1e-9)
  }

  func testDecayIsFrameRateIndependent() {
    func travel(hz: Double) -> Double {
      var p = 0.0, v = 1500.0
      for _ in 0..<Int(hz * 2) { let r = Decay.advance(velocity: v, dt: 1 / hz); p += r.delta; v = r.velocity }
      return p
    }
    XCTAssertEqual(travel(hz: 60), travel(hz: 120), accuracy: 1e-9)
  }

  func testSpringConvergesWithoutOvershootingFromRest() {
    var x = 100.0, v = 0.0
    for _ in 0..<240 {
      let r = Spring.advance(offset: x, velocity: v, dt: 1.0 / 120)
      XCTAssertGreaterThanOrEqual(r.offset, 0)
      XCTAssertLessThanOrEqual(r.offset, x + 1e-12)
      x = r.offset; v = r.velocity
    }
    XCTAssertLessThan(x, 0.5)
  }

  func testSpringStepsCompose() {
    let one = Spring.advance(offset: 50, velocity: -300, dt: 0.1)
    var s = (offset: 50.0, velocity: -300.0)
    for _ in 0..<10 { s = Spring.advance(offset: s.offset, velocity: s.velocity, dt: 0.01) }
    XCTAssertEqual(one.offset, s.offset, accuracy: 1e-9)
    XCTAssertEqual(one.velocity, s.velocity, accuracy: 1e-9)
  }

  func testVelocityTracker() {
    var t = VelocityTracker()
    for i in 0...10 { t.add(Vec2(0, Double(i) * 10), at: Double(i) * 0.01) }
    XCTAssertEqual(t.velocity(at: 0.1).y, 1000, accuracy: 1e-6)
    // Rested before lifting: no flick.
    XCTAssertEqual(t.velocity(at: 0.3), .zero)
    // Too slow: no flick.
    var slow = VelocityTracker()
    slow.add(Vec2(0, 0), at: 0); slow.add(Vec2(0, 1), at: 0.05)
    XCTAssertEqual(slow.velocity(at: 0.05), .zero)
    // Capped.
    var fast = VelocityTracker()
    fast.add(Vec2(0, 0), at: 0); fast.add(Vec2(0, 1000), at: 0.01)
    XCTAssertEqual(simd_length(fast.velocity(at: 0.01)), VelocityTracker.maximumSpeed, accuracy: 1e-6)
  }

  /// The fit reads an accelerating flick closer to the finger's speed at lift-off than the old
  /// first-to-last average did, and one stray sample does not throw it.
  func testVelocityTrackerFollowsAnAcceleratingFlick() {
    var t = VelocityTracker()
    let a = 20000.0   // pt/s^2: v(0.1 s) = 2000 pt/s
    for i in 0...12 {
      let time = Double(i) / 120
      t.add(Vec2(0, 0.5 * a * time * time), at: time)
    }
    let truth = a * 0.1
    let fitted = t.velocity(at: 0.1).y
    let average = (0.5 * a * 0.1 * 0.1) / 0.1   // first-to-last over 100 ms
    XCTAssertLessThan(abs(fitted - truth), abs(average - truth), "closer to the lift-off speed than the average")
    // A weighted line through a uniformly accelerating finger reads the speed at the samples'
    // weighted mean age (about 37 ms before lift-off at tau 30 ms, with the skew of the window):
    // 1259 of 2000 pt/s here, against 1000 for the average.
    XCTAssertGreaterThan(fitted, 0.6 * truth)
    XCTAssertLessThanOrEqual(fitted, truth * 1.001)
  }

  func testVelocityTrackerIsExactForConstantSpeedAtAnyFrameRate() {
    for hz in [60.0, 90, 120, 240] {
      var t = VelocityTracker()
      let n = Int(hz * 0.2)
      for i in 0...n { let time = Double(i) / hz; t.add(Vec2(300 * time, -700 * time), at: time) }
      let v = t.velocity(at: Double(n) / hz)
      XCTAssertEqual(v.x, 300, accuracy: 1e-6, "\(hz) Hz")
      XCTAssertEqual(v.y, -700, accuracy: 1e-6, "\(hz) Hz")
    }
  }

  /// A sample exactly one window older than the newest stays (6 frames at 60 Hz is 0.1 s).
  func testVelocityTrackerKeepsTheSampleOnTheWindowEdge() {
    var t = VelocityTracker()
    for i in 0...6 { t.add(Vec2(0, Double(i) * 10), at: Double(i) / 60) }
    XCTAssertEqual(t.sampleCount, 7)
  }

  func testVelocityTrackerIgnoresOneNoisySample() {
    var t = VelocityTracker()
    for i in 0...10 {
      let time = Double(i) / 120
      let jitter = i == 5 ? 12.0 : 0
      t.add(Vec2(0, 1000 * time + jitter), at: time)
    }
    XCTAssertEqual(t.velocity(at: 10.0 / 120).y, 1000, accuracy: 150)
  }

  func testFrameStatistics() {
    var s = FrameStatistics(slot: 1.0 / 120)
    var t = 10.0
    for i in 0..<120 { s.record(timestamp: t, work: 0.002); t += 1.0 / 120; _ = i }
    var snap = s.snapshot(now: t)
    XCTAssertEqual(snap.dropped, 0)
    XCTAssertEqual(snap.frames, 120)
    XCTAssertEqual(snap.worstIntervalMs, 1000.0 / 120, accuracy: 1e-6)
    // A 25 ms gap is two missed slots (25 / 8.33 = 3 slots).
    t += 0.025 - 1.0 / 120
    s.record(timestamp: t, work: 0.012)
    snap = s.snapshot(now: t)
    XCTAssertEqual(snap.dropped, 2)
    XCTAssertEqual(snap.maxWorkMs, 12, accuracy: 1e-9)
    // After sleeping, the first frame has no interval and costs no drop.
    s.idle()
    s.record(timestamp: t + 5, work: 0.001)
    XCTAssertEqual(s.snapshot(now: t + 5).dropped, 2)
    // Idle: nothing in the last second.
    XCTAssertEqual(s.snapshot(now: t + 9).fps, 0)
    s.reset()
    XCTAssertEqual(s.snapshot(now: t + 9).frames, 0)
  }

  func testReadoutRoundTrips() {
    let layout = NotebookLayout(pages: [Page(), Page()])
    let limits = CameraLimits(layout: layout, viewport: Vec2(834, 1194))
    var frame = FrameStatistics(slot: 1.0 / 60)
    frame.record(timestamp: 1, work: 0.003)
    let d = DiagnosticsSnapshot(camera: limits.openingCamera, limits: limits, pageCount: 2, phase: .idle, pull: 0, frame: frame.snapshot(now: 1))
    let kv = DiagnosticsSnapshot.parse(d.readout)
    XCTAssertEqual(kv["pages"], "2")
    XCTAssertEqual(kv["phase"], "idle")
    XCTAssertEqual(kv["viewport"], "834.0x1194.0")
    XCTAssertEqual(Double(kv["zoom"] ?? "") ?? 0, limits.fitZoom, accuracy: 1e-4)
    XCTAssertNotNil(kv["centre"])
  }
}
