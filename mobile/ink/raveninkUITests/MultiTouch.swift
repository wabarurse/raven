import XCTest

/// Multi-finger touch sequences for the ink gesture matrix (copied from ravenh's UI tests: the apps share no code). Public XCUITest offers
/// one-finger drags and a canned `pinch(withScale:)`, but no two-finger drag
/// and no compound gesture (pinch, then pan without lifting), so this drives
/// XCTest's own event synthesizer — the private `XCSynthesizedEventRecord` /
/// `XCPointerEventPath` pair that WebDriverAgent (Appium) has built on since
/// Xcode 8 — through the Objective-C runtime. Each `Finger` is one touch: where
/// it lands, where it moves (with the time offset of each move, in seconds
/// from the start of the gesture) and when it lifts; the fingers run
/// concurrently, so two fingers moving apart are a pinch, two moving together
/// a two-finger pan, and one path can do both in turn.
///
/// Test-bundle-only private API: if a future Xcode drops it, `available` is
/// false and the matrix fails loudly rather than silently passing.
enum MultiTouch {
  struct Finger {
    var start: CGPoint
    /// (point, seconds from the gesture's start) — strictly increasing times.
    var moves: [(CGPoint, TimeInterval)] = []
    var lift: TimeInterval
    /// When the finger lands, seconds from the gesture's start (a touch that joins one already resting on the glass).
    var down: TimeInterval = 0

    /// A straight move from the last point to `to`, spread over `duration`
    /// seconds in ~60 Hz steps (UIKit sees a smooth drag, not one jump).
    mutating func move(to: CGPoint, over duration: TimeInterval, startingAt: TimeInterval? = nil) {
      let from = moves.last?.0 ?? start
      let t0 = startingAt ?? moves.last?.1 ?? down
      let steps = max(2, Int(duration * 60))
      for i in 1...steps {
        let f = CGFloat(i) / CGFloat(steps)
        moves.append((CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f), t0 + duration * Double(i) / Double(steps)))
      }
      lift = max(lift, t0 + duration)
    }

    /// Stays put until `until` (the other finger is still moving).
    mutating func hold(until: TimeInterval) {
      let p = moves.last?.0 ?? start
      let t = moves.last?.1 ?? down
      if until > t { moves.append((p, until)); lift = max(lift, until) }
    }
  }

  private static let pathClass: AnyClass? = NSClassFromString("XCPointerEventPath")
  private static let recordClass: AnyClass? = NSClassFromString("XCSynthesizedEventRecord")

  static var available: Bool {
    pathClass != nil && recordClass != nil && XCUIDevice.shared.responds(to: NSSelectorFromString("eventSynthesizer"))
  }

  private typealias InitPath = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> AnyObject
  private typealias MoveTo = @convention(c) (AnyObject, Selector, CGPoint, TimeInterval) -> Void
  private typealias LiftUp = @convention(c) (AnyObject, Selector, TimeInterval) -> Void
  private typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject

  /// alloc + a struct-taking init, through the method's IMP (`perform` cannot
  /// pass a CGPoint). The retain the init consumes is balanced explicitly; the
  /// returned +1 is left to the test process (a handful of small objects).
  private static func construct(_ cls: AnyClass, _ sel: Selector, _ call: (AnyObject, IMP) -> AnyObject) -> AnyObject? {
    guard let raw = class_createInstance(cls, 0) as AnyObject?, let imp = class_getMethodImplementation(cls, sel) else { return nil }
    _ = Unmanaged.passRetained(raw)
    return call(raw, imp)
  }

  /// Runs the fingers as one touch sequence, in screen points (portrait, what
  /// `XCUIElement.frame` reports on the simulator), and waits for the
  /// synthesizer plus `settle` seconds of UIKit deceleration / bounce.
  /// `during` runs each closure about that many seconds after the gesture
  /// starts, while it is still playing (seconds from the start, in order).
  static func perform(_ fingers: [Finger], settle: TimeInterval = 0.8, during: [(TimeInterval, () -> Void)] = [], file: StaticString = #filePath, line: UInt = #line) {
    guard let pathClass, let recordClass, available else {
      return XCTFail("XCTest's event synthesizer (XCSynthesizedEventRecord / XCPointerEventPath) is not available in this Xcode", file: file, line: line)
    }
    let initRecord = NSSelectorFromString("initWithName:interfaceOrientation:")
    guard let record = construct(recordClass, initRecord, { raw, imp in
      unsafeBitCast(imp, to: InitRecord.self)(raw, initRecord, "ink gesture matrix" as NSString, UIInterfaceOrientation.portrait.rawValue)
    }) else { return XCTFail("could not create XCSynthesizedEventRecord", file: file, line: line) }
    let initPath = NSSelectorFromString("initForTouchAtPoint:offset:")
    let moveSel = NSSelectorFromString("moveToPoint:atOffset:")
    let liftSel = NSSelectorFromString("liftUpAtOffset:")
    guard let moveImp = class_getMethodImplementation(pathClass, moveSel), let liftImp = class_getMethodImplementation(pathClass, liftSel) else {
      return XCTFail("XCPointerEventPath lacks moveToPoint:atOffset: / liftUpAtOffset:", file: file, line: line)
    }
    for finger in fingers {
      guard let path = construct(pathClass, initPath, { raw, imp in unsafeBitCast(imp, to: InitPath.self)(raw, initPath, finger.start, finger.down) }) else {
        return XCTFail("could not create XCPointerEventPath", file: file, line: line)
      }
      for (point, at) in finger.moves { unsafeBitCast(moveImp, to: MoveTo.self)(path, moveSel, point, at) }
      // Strictly after the last move (the synthesizer rejects equal offsets).
      unsafeBitCast(liftImp, to: LiftUp.self)(path, liftSel, max(finger.lift, finger.moves.last?.1 ?? 0) + 0.03)
      _ = (record as AnyObject).perform(NSSelectorFromString("addPointerEventPath:"), with: path)
    }
    guard let synthesizer = XCUIDevice.shared.perform(NSSelectorFromString("eventSynthesizer"))?.takeUnretainedValue() else {
      return XCTFail("XCUIDevice has no eventSynthesizer", file: file, line: line)
    }
    let done = XCTestExpectation(description: "gesture synthesized")
    var failure: Error?
    let completion: @convention(block) (Bool, Error?) -> Void = { _, error in failure = error; done.fulfill() }
    _ = synthesizer.perform(NSSelectorFromString("synthesizeEvent:completion:"), with: record, with: unsafeBitCast(completion, to: AnyObject.self))
    let longest = fingers.map(\.lift).max() ?? 0
    // The gesture plays in the app while the test runs on: `during` looks at
    // the screen mid-gesture (a stroke still in progress).
    let started = Date()
    for (at, look) in during.sorted(by: { $0.0 < $1.0 }) {
      let wait = at - Date().timeIntervalSince(started)
      if wait > 0 { Thread.sleep(forTimeInterval: wait) }
      look()
    }
    XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: longest + 10), .completed, "the synthesizer did not finish", file: file, line: line)
    if let failure { XCTFail("synthesizing the gesture failed: \(failure)", file: file, line: line) }
    Thread.sleep(forTimeInterval: settle)
  }

  // MARK: Gestures

  static func drag(from: CGPoint, to: CGPoint, duration: TimeInterval = 0.4, settle: TimeInterval = 0.8) {
    var f = Finger(start: from, lift: 0)
    f.move(to: to, over: duration)
    perform([f], settle: settle)
  }

  /// Two fingers `gap` points apart (side by side), moving together by `by`.
  static func twoFingerDrag(from centre: CGPoint, by: CGVector, gap: CGFloat = 60, duration: TimeInterval = 0.4, settle: TimeInterval = 0.8) {
    var a = Finger(start: CGPoint(x: centre.x - gap / 2, y: centre.y), lift: 0)
    var b = Finger(start: CGPoint(x: centre.x + gap / 2, y: centre.y), lift: 0)
    a.move(to: CGPoint(x: a.start.x + by.dx, y: a.start.y + by.dy), over: duration)
    b.move(to: CGPoint(x: b.start.x + by.dx, y: b.start.y + by.dy), over: duration)
    perform([a, b], settle: settle)
  }

  /// Two fingers on a diagonal through `centre`, `from` points apart at first
  /// and `to` apart at the end: `to > from` zooms in, `to < from` zooms out.
  ///
  /// The fingers first drift together by `lead` (a short two-finger pan, the
  /// spread unchanged) before they part. Measured on the simulator (iPhone 17
  /// and iPad Pro clones, Xcode 26): the synthesizer plays a path whose
  /// centroid does not move in ~0.17 s regardless of `duration` — nine
  /// touch frames for the whole pinch — so if the app's main thread is busy
  /// for ~100 ms when the fingers land (it is still settling the previous
  /// step), UIKit coalesces the early frames into one jump, the pinch
  /// recognizer begins with its baseline near the final spread, and the same
  /// path zooms ~1.15× instead of ~1.5× (the iPhone flake in the review of
  /// #99). A path with centroid motion is played in real time; with the
  /// lead-in the spread is constant during any such stall and the pinch
  /// begins when the spread starts to change, so the zoom is the ratio of
  /// the spreads every run. A real finger's pinch spans 300 ms or more and
  /// never hits this; the app is not involved.
  static func pinch(at centre: CGPoint, from: CGFloat, to: CGFloat, lead: CGVector = CGVector(dx: 0, dy: 24), duration: TimeInterval = 0.5, settle: TimeInterval = 1.2) {
    var (a, b) = pinchFingers(at: centre, apart: from)
    let led = CGPoint(x: centre.x + lead.dx, y: centre.y + lead.dy)
    a.move(to: offset(led, -from / 2), over: 0.4)
    b.move(to: offset(led, from / 2), over: 0.4)
    a.move(to: offset(led, -to / 2), over: duration)
    b.move(to: offset(led, to / 2), over: duration)
    perform([a, b], settle: settle)
  }

  /// A pinch that becomes a two-finger pan without lifting: the fingers go
  /// from `from` to `to` apart, then both move by `drag`. (Led in along
  /// `drag`'s direction by a few points, for the reason `pinch` gives.)
  /// `rest` > 0 holds the fingers still before they lift (no fling).
  static func pinchThenDrag(at centre: CGPoint, from: CGFloat, to: CGFloat, drag: CGVector, duration: TimeInterval = 0.5, rest: TimeInterval = 0, settle: TimeInterval = 1.2) {
    var (a, b) = pinchFingers(at: centre, apart: from)
    let length = max(1, hypot(drag.dx, drag.dy))
    let led = CGPoint(x: centre.x + 24 * drag.dx / length, y: centre.y + 24 * drag.dy / length)
    a.move(to: offset(led, -from / 2), over: 0.4)
    b.move(to: offset(led, from / 2), over: 0.4)
    a.move(to: offset(led, -to / 2), over: duration)
    b.move(to: offset(led, to / 2), over: duration)
    a.move(to: CGPoint(x: offset(led, -to / 2).x + drag.dx, y: offset(led, -to / 2).y + drag.dy), over: duration)
    b.move(to: CGPoint(x: offset(led, to / 2).x + drag.dx, y: offset(led, to / 2).y + drag.dy), over: duration)
    if rest > 0 { a.hold(until: 0.4 + 3 * duration + rest); b.hold(until: 0.4 + 3 * duration + rest) }
    perform([a, b], settle: settle)
  }

  /// A two-finger pan that becomes a pinch without lifting.
  static func dragThenPinch(at centre: CGPoint, drag: CGVector, from: CGFloat, to: CGFloat, duration: TimeInterval = 0.5, settle: TimeInterval = 1.2) {
    var (a, b) = pinchFingers(at: centre, apart: from)
        let moved = CGPoint(x: centre.x + drag.dx, y: centre.y + drag.dy)
    a.move(to: offset(moved, -from / 2), over: duration)
    b.move(to: offset(moved, from / 2), over: duration)
    a.move(to: offset(moved, -to / 2), over: duration)
    b.move(to: offset(moved, to / 2), over: duration)
    perform([a, b], settle: settle)
  }

  /// A finger that rests on the glass for `rest` seconds before dragging —
  /// how a person actually starts a careful pan (or puts a hand down, then
  /// moves). Every recognizer that recognises on a held touch (a long-press)
  /// gets its chance first; the drag must still move the content.
  static func restThenDrag(from: CGPoint, to: CGPoint, rest: TimeInterval = 0.8, duration: TimeInterval = 0.8, settle: TimeInterval = 1.0) {
    var f = Finger(start: from, lift: 0)
    f.hold(until: rest)
    f.move(to: to, over: duration, startingAt: rest)
    perform([f], settle: settle)
  }

  /// Two fingers rest for `rest` seconds, then spread from `from` to `to` apart.
  static func restThenPinch(at centre: CGPoint, from: CGFloat, to: CGFloat, rest: TimeInterval = 0.8, duration: TimeInterval = 0.6, settle: TimeInterval = 1.2) {
    var (a, b) = pinchFingers(at: centre, apart: from)
    a.hold(until: rest); b.hold(until: rest)
    a.move(to: offset(centre, -to / 2), over: duration, startingAt: rest)
    b.move(to: offset(centre, to / 2), over: duration, startingAt: rest)
    perform([a, b], settle: settle)
  }

  /// Two fingers rest, then pan together by `by`.
  static func restThenTwoFingerDrag(from centre: CGPoint, by: CGVector, rest: TimeInterval = 0.8, duration: TimeInterval = 0.6, settle: TimeInterval = 1.2) {
    var (a, b) = pinchFingers(at: centre, apart: 120)
    a.hold(until: rest); b.hold(until: rest)
    let ea = offset(centre, -60), eb = offset(centre, 60)
    a.move(to: CGPoint(x: ea.x + by.dx, y: ea.y + by.dy), over: duration, startingAt: rest)
    b.move(to: CGPoint(x: eb.x + by.dx, y: eb.y + by.dy), over: duration, startingAt: rest)
    perform([a, b], settle: settle)
  }

  private static func pinchFingers(at centre: CGPoint, apart: CGFloat) -> (Finger, Finger) {
    (Finger(start: offset(centre, -apart / 2), lift: 0), Finger(start: offset(centre, apart / 2), lift: 0))
  }

  /// A point `d` along the 45° diagonal from `centre` (d < 0: up-left).
  private static func offset(_ centre: CGPoint, _ d: CGFloat) -> CGPoint {
    let k = d / sqrt(2)
    return CGPoint(x: centre.x + k, y: centre.y + k)
  }
}
