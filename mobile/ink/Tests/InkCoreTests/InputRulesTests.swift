import XCTest
@testable import InkCore

/// Palm rejection and finger-versus-pencil roles, pressure decorators, configuration persistence, camera history, statistics.
final class InputRulesTests: XCTestCase {
  // MARK: Touch arbiter

  final class Spy: TouchArbiterObserver {
    var changes = 0
    func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter) { changes += 1 }
  }

  func testWithPencilOnlyEveryFingerMovesThePage() {
    let a = TouchArbiter(pencilOnly: true)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1), .movement)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 1.01), .movement)
    XCTAssertEqual(a.fingers(with: .movement), [1, 2])
  }

  func testAFingerDrawsAloneAndTwoFingersMove() {
    let a = TouchArbiter(pencilOnly: false)
    let spy = Spy()
    a.observers.add(spy)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1), .stylus)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 1.05), .movement)
    XCTAssertEqual(a.role(of: 1), .movement, "the first finger is promoted")
    XCTAssertEqual(spy.changes, 1)
    a.fingerEnded(2)
    XCTAssertEqual(a.role(of: 1), .movement, "and stays a moving finger until it lifts")
    a.fingerEnded(1)
    XCTAssertEqual(a.fingerBegan(3, majorRadius: 10, at: 3), .stylus, "the next lone finger draws again")
  }

  func testAPalmNeverMovesOrDraws() {
    for pencilOnly in [true, false] {
      let a = TouchArbiter(pencilOnly: pencilOnly, palmRadius: 24)
      XCTAssertEqual(a.fingerBegan(1, majorRadius: 40, at: 1), .ignored)
      XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 1.01), pencilOnly ? .movement : .stylus, "a real finger beside the palm still works")
    }
    let a = TouchArbiter(pencilOnly: true, palmRadius: 24)
    a.fingerBegan(1, majorRadius: 10, at: 1)
    a.fingerMoved(1, majorRadius: 30)
    XCTAssertEqual(a.role(of: 1), .ignored, "a contact that grows to palm size stops counting")
  }

  /// iPads report contact radii in steps of about 10.4 points; a thumb or a flat finger panning reads 31 (the
  /// simulator's synthesized finger 32.7). Those must move the page; a palm (40 and up) must not.
  func testAThumbIsAFingerAndAPalmIsAPalmAtTheDefaultRadius() {
    let a = TouchArbiter(pencilOnly: true)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 31.27, at: 1), .movement)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 32.67, at: 1.01), .movement)
    a.fingerMoved(1, majorRadius: 31.27)
    XCTAssertEqual(a.role(of: 1), .movement, "pressing a little harder mid-pan does not stop the pan")
    XCTAssertEqual(a.fingerBegan(3, majorRadius: 41.7, at: 1.02), .movement, "beside fingers moving the page, 41.6 is a pressed thumb")
    let lone = TouchArbiter(pencilOnly: true)
    XCTAssertEqual(lone.fingerBegan(1, majorRadius: 41.7, at: 1), .ignored, "alone, 41.6 is a palm")
    XCTAssertEqual(lone.fingerBegan(2, majorRadius: 72.8, at: 1.01), .ignored, "and 72.8 is a palm beside anything")
  }

  /// The pinch regression of step 3 (owner, iPad): a thumb that pressed to 41.6 mid-pinch became a palm, the zoom
  /// stopped and the pinch went on as a pan. Fingers moving the page together have the pinch's palm size.
  func testAPinchingThumbThatPressesStaysInThePinch() {
    let a = TouchArbiter(pencilOnly: true)
    let spy = Spy()
    a.observers.add(spy)
    a.fingerBegan(1, majorRadius: 20.8, at: 1)
    a.fingerBegan(2, majorRadius: 20.8, at: 1.02)
    for r in [31.2, 41.6, 52.0, 62.4] { a.fingerMoved(1, majorRadius: r) }
    XCTAssertEqual(a.fingers(with: .movement), [1, 2])
    a.fingerEnded(2)
    a.fingerMoved(1, majorRadius: 52.0)
    XCTAssertEqual(a.role(of: 1), .movement, "the thumb left after the pinch goes on panning")
    a.fingerMoved(1, majorRadius: 72.8)
    XCTAssertEqual(a.role(of: 1), .ignored, "a palm-sized contact still stops")
    XCTAssertEqual(spy.changes, 1)
    XCTAssertEqual(a.statistics.largestRadius, 72.8)
    XCTAssertEqual(a.statistics.mostMoving, 2)
  }

  func testALoneFingerThatGrowsIsAPalmUntilASecondFingerMakesItAPinch() {
    let a = TouchArbiter(pencilOnly: true)
    a.fingerBegan(1, majorRadius: 31.2, at: 1)
    a.fingerMoved(1, majorRadius: 41.6)
    XCTAssertEqual(a.role(of: 1), .ignored, "a lone contact that grows to 40 stops panning")
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 20.8, at: 1.08), .movement)
    XCTAssertEqual(a.role(of: 1), .movement, "thumb first, then the index: a pinch")
    XCTAssertEqual(a.statistics.revived, 1)

    let b = TouchArbiter(pencilOnly: true)
    b.fingerBegan(1, majorRadius: 31.2, at: 1)
    b.fingerMoved(1, majorRadius: 72.8)
    b.fingerBegan(2, majorRadius: 20.8, at: 1.08)
    XCTAssertEqual(b.role(of: 1), .ignored, "a contact that reached palm size beside anything is not brought back")

    let drawing = TouchArbiter(pencilOnly: false)
    XCTAssertEqual(drawing.fingerBegan(1, majorRadius: 41.6, at: 1), .ignored)
    XCTAssertEqual(drawing.fingerBegan(2, majorRadius: 20.8, at: 1.1), .stylus, "finger drawing: a resting palm stays a palm, the finger draws")
    XCTAssertEqual(drawing.role(of: 1), .ignored)
    XCTAssertEqual(drawing.fingerBegan(3, majorRadius: 41.6, at: 1.2), .ignored, "and a palm landing beside a drawing finger is a palm")
    XCTAssertEqual(drawing.role(of: 2), .stylus)
  }

  func testFingersThePencilHoldsAreNeverBroughtBack() {
    let a = TouchArbiter(pencilOnly: true, grace: 0.4)
    a.fingerBegan(1, majorRadius: 41.6, at: 1)
    a.pencilBegan(9, at: 1.1)
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 20.8, at: 1.2), .ignored)
    a.pencilEnded(9, at: 2)
    XCTAssertEqual(a.fingerBegan(3, majorRadius: 20.8, at: 2.5), .movement, "after the grace a finger pans")
    XCTAssertEqual(a.fingers(with: .movement), [3], "the resting palm and the finger that landed with the Pencil stay ignored")
  }

  func testWhileThePencilIsDownAndForAGraceAfterFingersDoNothing() {
    let a = TouchArbiter(pencilOnly: true, grace: 0.4)
    let spy = Spy()
    a.observers.add(spy)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1), .movement)
    a.pencilBegan(100, at: 2)
    XCTAssertEqual(a.role(of: 1), .ignored, "a pan in progress stops when the Pencil lands")
    XCTAssertEqual(spy.changes, 1)
    XCTAssertTrue(a.isPencilActive(at: 2.5))
    XCTAssertEqual(a.fingerBegan(2, majorRadius: 10, at: 2.5), .ignored, "a finger landing during the stroke is a palm")
    a.pencilEnded(100, at: 3)
    XCTAssertTrue(a.isPencilActive(at: 3.2), "inside the grace")
    XCTAssertEqual(a.fingerBegan(3, majorRadius: 10, at: 3.2), .ignored)
    XCTAssertFalse(a.isPencilActive(at: 3.5))
    XCTAssertEqual(a.fingerBegan(4, majorRadius: 10, at: 3.5), .movement, "after the grace fingers move the page again")
    XCTAssertEqual(a.role(of: 3), .ignored, "but a finger that landed in the grace stays ignored for its whole life")
    a.fingerEnded(3)
    a.fingerEnded(2)
    a.fingerEnded(1)
    XCTAssertEqual(a.fingers(with: .ignored), [])
  }

  func testThePencilStopsAFingerStrokeToo() {
    let a = TouchArbiter(pencilOnly: false)
    XCTAssertEqual(a.fingerBegan(1, majorRadius: 10, at: 1), .stylus)
    a.pencilBegan(9, at: 1.5)
    XCTAssertEqual(a.role(of: 1), .ignored)
    a.reset()
    XCTAssertFalse(a.isPencilActive(at: 1.6))
  }

  // MARK: Pressure

  func testForceResponseEndsAndNeutral() {
    let neutralForce = pow(ForceResponseCurve.neutral, 1 / ForceResponseCurve.easing) * ForceResponseCurve.firmForce
    func factor(_ s: Double, _ force: Double) -> Double { ForceResponseCurve(sensitivity: s).widthFactor(PressureInput(force: force, hasForce: true)) }
    XCTAssertEqual(factor(1, 0), 0.514, accuracy: 0.001, "the light end is the old 0.51x")
    XCTAssertEqual(factor(1, 0), pow(2, -0.96), accuracy: 1e-12)
    XCTAssertEqual(factor(1, ForceResponseCurve.firmForce), 3.4, accuracy: 1e-9, "firm force: 3.4x (was 2.7x)")
    XCTAssertEqual(factor(1, 1), 3.4, accuracy: 1e-9, "beyond firm force stays there")
    XCTAssertEqual(factor(0.5, ForceResponseCurve.firmForce), sqrt(3.4), accuracy: 1e-9)
    for s in [0.0, 0.25, 1.0] { XCTAssertEqual(factor(s, neutralForce), 1, accuracy: 1e-12, "neutral force is the chosen thickness") }
    for force in stride(from: 0.0, through: 1.0, by: 0.05) { XCTAssertEqual(factor(0, force), 1, "sensitivity 0 is constant") }
  }

  func testForceResponseIsSmoothAndMonotonicAndTheClampDoesNotCapIt() {
    let curve = PressureCurveFactory.make(sensitivity: 1)
    var last = 0.0, lastSlope = 0.0
    let step = 0.001
    for i in 0...Int(ForceResponseCurve.firmForce / step) {
      let force = Double(i) * step
      let f = curve.widthFactor(PressureInput(force: force, hasForce: true))
      XCTAssertGreaterThanOrEqual(f, last, "monotonic at force \(force)")
      if i > 5 { XCTAssertLessThan(abs((f - last) / step - lastSlope), 1.0, "no kink at force \(force)") }
      lastSlope = (f - last) / step
      last = f
    }
    XCTAssertEqual(last, 3.4, accuracy: 1e-9, "the clamp (0.3...4) leaves the top alone")
    XCTAssertGreaterThan(curve.widthFactor(PressureInput(force: 0, hasForce: true)), 0.5)
  }

  func testClampAndSpeedDecoratorsWrapAnyCurve() {
    struct Wild: PressureCurve { func widthFactor(_ input: PressureInput) -> Double { input.force * 100 } }
    let clamped = ClampedPressureCurve(Wild(), lower: 0.5, upper: 2)
    XCTAssertEqual(clamped.widthFactor(PressureInput(force: 0, hasForce: true)), 0.5)
    XCTAssertEqual(clamped.widthFactor(PressureInput(force: 1, hasForce: true)), 2)
    let thinning = SpeedThinningCurve(ForceResponseCurve(sensitivity: 0), strength: 1, referenceSpeed: 100)
    XCTAssertEqual(thinning.widthFactor(PressureInput(force: 0, hasForce: false, speed: 0)), 1)
    XCTAssertEqual(thinning.widthFactor(PressureInput(force: 0, hasForce: false, speed: 100)), 1 - SpeedThinningCurve.maximumThinning, accuracy: 1e-12)
    XCTAssertEqual(thinning.widthFactor(PressureInput(force: 0.4, hasForce: true, speed: 1000)), 1, "a Pencil's force is not thinned by speed")
    var last = 2.0
    for v in stride(from: 0.0, through: 150, by: 10) {
      let f = thinning.widthFactor(PressureInput(force: 0, hasForce: false, speed: v))
      XCTAssertLessThanOrEqual(f, last + 1e-12, "monotonic")
      last = f
    }
  }

  func testTheFactoryStacksTheDecoratorsAndSensitivityZeroIsFlat() {
    let flat = PressureCurveFactory.make(sensitivity: 0)
    for force in stride(from: 0.0, through: 1.0, by: 0.1) { XCTAssertEqual(flat.widthFactor(PressureInput(force: force, hasForce: true)), 1, accuracy: 1e-12) }
    for speed in [0.0, 500, 5000] { XCTAssertEqual(flat.widthFactor(PressureInput(force: 0, hasForce: false, speed: speed)), 1, accuracy: 1e-12) }
    let strong = PressureCurveFactory.make(sensitivity: 1)
    XCTAssertLessThanOrEqual(strong.widthFactor(PressureInput(force: 1, hasForce: true)), 4)
    XCTAssertGreaterThanOrEqual(strong.widthFactor(PressureInput(force: 0, hasForce: true)), 0.3)
    XCTAssertGreaterThan(strong.widthFactor(PressureInput(force: 0.5, hasForce: true)), strong.widthFactor(PressureInput(force: 0.1, hasForce: true)))
  }

  func testTheTaperMapsTheSliderToLengthAndTip() {
    XCTAssertEqual(TipTaper(sharpness: 0, thickness: 4).length, 0)
    XCTAssertEqual(TipTaper(sharpness: 0, thickness: 4).factor(atDistanceFromEnd: 0), 1, "round blunt ends")
    XCTAssertEqual(TipTaper(sharpness: 1, thickness: 4).length, 10)
    XCTAssertEqual(TipTaper(sharpness: 1, thickness: 4).factor(atDistanceFromEnd: 0), 0.08, accuracy: 1e-12)
    XCTAssertEqual(TipTaper(sharpness: 1, thickness: 4).factor(atDistanceFromEnd: 10), 1)
    XCTAssertEqual(TipTaper(sharpness: 5, thickness: 4).sharpness, 1, "clamped")
    var last = 0.0
    for d in stride(from: 0.0, through: 10, by: 0.5) {
      let f = TipTaper(sharpness: 1, thickness: 4).factor(atDistanceFromEnd: d)
      XCTAssertGreaterThanOrEqual(f, last)
      last = f
    }
  }

  // MARK: Configuration

  func testTheConfigurationIsSavedAndReadBackAndSanitised() {
    let name = "ink-config-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: name) }
    let defaults = UserDefaults(suiteName: name)!
    let store = PenConfigurationStore(defaults: defaults)
    XCTAssertEqual(store.configuration, .default)
    final class Spy: PenConfigurationObserver { var n = 0; func penConfigurationDidChange(_ store: PenConfigurationStore) { n += 1 } }
    let spy = Spy()
    store.observers.add(spy)
    store.configuration.thickness = 5
    store.configuration.tipSharpness = 9
    store.configuration.color = InkColor(hex: 0xFF8800)
    XCTAssertEqual(store.configuration.tipSharpness, 1, "clamped")
    XCTAssertEqual(spy.n, 3)
    store.configuration.thickness = 5   // no change: no notification
    XCTAssertEqual(spy.n, 3)
    let again = PenConfigurationStore(defaults: defaults)
    XCTAssertEqual(again.configuration, store.configuration)
    XCTAssertEqual(again.configuration.color, InkColor(hex: 0xFF8800))
    defaults.set(Data("junk".utf8), forKey: PenConfigurationStore.defaultsKey)
    XCTAssertEqual(PenConfigurationStore(defaults: defaults).configuration, .default)
    XCTAssertEqual(PenConfiguration(thickness: .nan, colorPacked: 0, pressureSensitivity: -3, tipSharpness: .infinity).sanitized.thickness, PenConfiguration.default.thickness)
    XCTAssertEqual(PenConfiguration(thickness: 99, colorPacked: 0, pressureSensitivity: 0.5, tipSharpness: 0.5).sanitized.thickness, 5)
    XCTAssertEqual(PenConfiguration(thickness: 0.01, colorPacked: 0, pressureSensitivity: 0.5, tipSharpness: 0.5).sanitized.thickness, 0.1)
    XCTAssertEqual(PenConfiguration.thicknessRange, 0.1...5.0)
    XCTAssertEqual(PenConfiguration.default.thickness, 2.2, "the default is inside the new range and unchanged")
  }

  func testASavedThicknessOfEightBecomesFive() throws {
    // A preference saved while the range was 0.4...16.
    let defaults = UserDefaults(suiteName: "ink-pen-old-\(UUID().uuidString)")!
    var old = PenConfiguration.default
    old.thickness = 8
    defaults.set(try JSONEncoder().encode(old), forKey: PenConfigurationStore.defaultsKey)
    let store = PenConfigurationStore(defaults: defaults)
    XCTAssertEqual(store.configuration.thickness, 5)
    XCTAssertEqual(store.configuration.pressureSensitivity, old.pressureSensitivity)
    store.configuration.thickness = 0.02
    XCTAssertEqual(store.configuration.thickness, 0.1)
  }

  func testPencilOnlyDefaultsOnAndPersists() {
    let name = "ink-prefs-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: name) }
    let defaults = UserDefaults(suiteName: name)!
    let prefs = InkPreferences(defaults: defaults)
    XCTAssertTrue(prefs.drawWithPencilOnly)
    prefs.drawWithPencilOnly = false
    XCTAssertFalse(InkPreferences(defaults: defaults).drawWithPencilOnly)
  }

  // MARK: Camera history

  func testTheCameraAtATimeIsTheOneThatWasInForceThen() {
    var history = CameraHistory(capacity: 3)
    XCTAssertNil(history.camera(at: 1))
    let a = Camera(centre: Vec2(0, 0), zoom: 1, viewport: Vec2(100, 100))
    let b = Camera(centre: Vec2(0, 10), zoom: 1, viewport: Vec2(100, 100))
    let c = Camera(centre: Vec2(0, 20), zoom: 1, viewport: Vec2(100, 100))
    history.record(a, at: 1)
    history.record(a, at: 1.5)   // unchanged: not stored twice
    history.record(b, at: 2)
    history.record(c, at: 3)
    XCTAssertEqual(history.camera(at: 0.5), a, "before the first record: the earliest")
    XCTAssertEqual(history.camera(at: 1.9), a)
    XCTAssertEqual(history.camera(at: 2), b)
    XCTAssertEqual(history.camera(at: 99), c)
    history.record(Camera(centre: Vec2(0, 30), zoom: 1, viewport: Vec2(100, 100)), at: 4)
    XCTAssertEqual(history.camera(at: 1.1), b, "old entries fall out at the capacity")
  }

  func testTheRecorderFollowsADriver() {
    let driver = ScriptedDriver(layout: NotebookLayout(pages: [Page()]), viewport: Vec2(834, 1194))
    var now = 10.0
    let recorder = CameraRecorder(source: driver, clock: { now })
    let opening = driver.camera
    now = 11
    let moved = Camera(centre: opening.centre + Vec2(0, 5), zoom: opening.zoom, viewport: opening.viewport)
    driver.show(moved)
    XCTAssertEqual(recorder.camera(at: 10.5), opening)
    XCTAssertEqual(recorder.camera(at: 11.5), moved)
  }

  func testACameraMadeInATickIsStampedWithTheFramesTargetTime() {
    let driver = ScriptedDriver(layout: NotebookLayout(pages: [Page()]), viewport: Vec2(834, 1194))
    var now = 10.0
    let recorder = CameraRecorder(source: driver, clock: { now })
    let opening = driver.camera
    let moved = Camera(centre: opening.centre + Vec2(0, 5), zoom: opening.zoom, viewport: opening.viewport)
    // The tick starts at 10.000, the frame reaches the glass at 10.0083 (one 120 Hz slot later).
    now = 10.000
    recorder.stampOverride = 10.0083
    driver.show(moved)
    recorder.stampOverride = nil
    XCTAssertEqual(recorder.camera(at: 10.004), opening, "a sample made before the frame was on the glass is placed under the old camera")
    XCTAssertEqual(recorder.camera(at: 10.0083), moved)
    // Without the override (a camera set by a finger) the clock is used.
    let again = Camera(centre: opening.centre + Vec2(0, 9), zoom: opening.zoom, viewport: opening.viewport)
    now = 10.5
    driver.show(again)
    XCTAssertEqual(recorder.camera(at: 10.5), again)
  }

  // MARK: Statistics and the latency policy

  func testPenPathStatistics() {
    let s = PenPathStatistics(window: 4)
    XCTAssertEqual(s.snapshot, .empty)
    s.recordFrame(cpu: 0.0004, samples: 3, predicted: 2)
    s.recordFrame(cpu: 0.0002, samples: 0, predicted: 0)
    s.recordFrame(cpu: 0.0006, samples: 5, predicted: 1)
    s.recordPresented(touch: 10, presented: 10.012)
    s.recordPresented(touch: 11, presented: 11.020)
    let snap = s.snapshot
    XCTAssertEqual(snap.samplesPerFrame, 4, accuracy: 1e-12, "frames with no samples are not averaged in")
    XCTAssertEqual(snap.cpuMs, 0.5, accuracy: 1e-9)
    XCTAssertEqual(snap.worstCpuMs, 0.6, accuracy: 1e-9)
    XCTAssertEqual(snap.predicted, 1)
    XCTAssertEqual(snap.lastTouchToPresentMs, 20, accuracy: 1e-6)
    XCTAssertEqual(snap.meanTouchToPresentMs, 16, accuracy: 1e-6)
    XCTAssertEqual(snap.worstTouchToPresentMs, 20, accuracy: 1e-6)
    XCTAssertEqual(snap.frames, 3)
    s.reset()
    XCTAssertEqual(s.snapshot, .empty)
  }

  func testLatencyPolicyDefaultsAndLimits() {
    XCTAssertTrue(LatencyPolicy.lowLatency.usePredictedTouches)
    XCTAssertTrue(LatencyPolicy.lowLatency.consumeAtFrameStart)
    XCTAssertEqual(LatencyPolicy.lowLatency.maximumDrawableCount, 3, "three until the iPad shows two do not stall")
    XCTAssertEqual(LatencyPolicy.baseline, LatencyPolicy(usePredictedTouches: false, consumeAtFrameStart: false, maximumDrawableCount: 3))
    XCTAssertEqual(LatencyPolicy(maximumDrawableCount: 9).maximumDrawableCount, 3)
    XCTAssertEqual(LatencyPolicy(maximumDrawableCount: 0).maximumDrawableCount, 2)
  }
}
