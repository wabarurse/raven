import XCTest

/// Shared by the UI test classes: launching ravenink with flags, polling the `ink-readout` label
/// (`DiagnosticsSnapshot.readout`: camera, notebook, movement, frame statistics and what the ink
/// renderer drew) and the frame-budget assertion.
///
/// Frame budgets (override with RAVENINK_FRAME_BUDGET_MS / RAVENINK_WORK_BUDGET_MS, passed to the
/// test runner as TEST_RUNNER_RAVENINK_...):
///   - worst gap between two frames of a run: 50 ms on the simulator (3 slots at 60 Hz); on the
///     iPad Pro use 12 (1.5 slots at 120 Hz).
///   - worst CPU time per frame: 25 ms on the simulator; on the iPad use 5.

class InkTestCase: XCTestCase {
  struct Readout {
    var zoom = 1.0
    var fit = 1.0
    var maxZoom = 1.0
    var centre = CGPoint.zero
    var viewport = CGSize.zero
    var content = CGSize.zero
    var pages = 0
    var phase = ""
    var pull = 0.0
    var frames = 0
    var worstMs = 0.0
    var workMs = 0.0
    var dropped = 0
    var strokes = 0
    var segments = 0
    var drawn = 0
    var gpuBytes = 0
    var raw = ""

    init?(_ label: String) {
      guard label.contains("zoom="), label.contains("centre=") else { return nil }
      raw = label
      for part in label.split(separator: " ") {
        let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { continue }
        func pair(_ sep: Character) -> (Double, Double)? {
          let p = kv[1].split(separator: sep).compactMap { Double($0) }
          return p.count == 2 ? (p[0], p[1]) : nil
        }
        switch kv[0] {
        case "zoom": zoom = Double(kv[1]) ?? zoom
        case "fit": fit = Double(kv[1]) ?? fit
        case "maxzoom": maxZoom = Double(kv[1]) ?? maxZoom
        case "centre": if let p = pair(",") { centre = CGPoint(x: p.0, y: p.1) }
        case "strokes": strokes = Int(kv[1]) ?? 0
        case "segments": segments = Int(kv[1]) ?? 0
        case "drawn": drawn = Int(kv[1]) ?? 0
        case "gpuBytes": gpuBytes = Int(kv[1]) ?? 0
        case "viewport": if let p = pair("x") { viewport = CGSize(width: p.0, height: p.1) }
        case "content": if let p = pair("x") { content = CGSize(width: p.0, height: p.1) }
        case "pages": pages = Int(kv[1]) ?? 0
        case "phase": phase = kv[1]
        case "pull": pull = Double(kv[1]) ?? 0
        case "frames": frames = Int(kv[1]) ?? 0
        case "worstMs": worstMs = Double(kv[1]) ?? 0
        case "workMs": workMs = Double(kv[1]) ?? 0
        case "dropped": dropped = Int(kv[1]) ?? 0
        default: break
        }
      }
    }

    /// Where the page point `p` is on screen (view points).
    func viewPoint(of p: CGPoint) -> CGPoint {
      CGPoint(x: (p.x - centre.x) * zoom + viewport.width / 2, y: (p.y - centre.y) * zoom + viewport.height / 2)
    }

    /// The page point under the view point `v`.
    func pagePoint(under v: CGPoint) -> CGPoint {
      CGPoint(x: (v.x - viewport.width / 2) / zoom + centre.x, y: (v.y - viewport.height / 2) / zoom + centre.y)
    }

    var pageMidX: Double { content.width / 2 }
    var screenCentre: CGPoint { CGPoint(x: viewport.width / 2, y: viewport.height / 2) }
  }

  var app: XCUIApplication!
  let frameBudgetMs = Double(ProcessInfo.processInfo.environment["RAVENINK_FRAME_BUDGET_MS"] ?? "") ?? 50
  let workBudgetMs = Double(ProcessInfo.processInfo.environment["RAVENINK_WORK_BUDGET_MS"] ?? "") ?? 25

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
  }

  override func tearDown() {
    XCUIDevice.shared.orientation = .portrait
  }

  @discardableResult
  func launch(pages: Int = 5, start: String = "top", extra: [String] = []) throws -> Readout {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_PAGES", "\(pages)", "-RAVENINK_START", start] + extra
    app.launch()
    return try readout(where: { $0.phase == "idle" && $0.viewport.width > 0 }, "the notebook opens")
  }

  /// Polls the readout until `predicate` holds and the label has stopped changing (the camera is at rest).
  func readout(where predicate: (Readout) -> Bool, _ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    let label = app.staticTexts["ink-readout"]
    let deadline = Date().addingTimeInterval(timeout)
    var last: Readout?
    var previous: Readout?
    repeat {
      if label.exists, let r = Readout(label.label) {
        last = r
        if predicate(r), let p = previous, p.raw == r.raw { return r }
        previous = r
      }
      Thread.sleep(forTimeInterval: 0.3)
    } while Date() < deadline
    XCTFail("\(what) — last readout: \(last?.raw ?? "none")", file: file, line: line)
    throw NSError(domain: "InkGestureMatrix", code: 1, userInfo: [NSLocalizedDescriptionKey: what])
  }

  func atRest(_ what: String, file: StaticString = #filePath, line: UInt = #line) throws -> Readout {
    try readout(where: { $0.phase == "idle" }, what, file: file, line: line)
  }

  /// No frame of the gesture was late or expensive.
  func assertSmooth(_ r: Readout, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertGreaterThan(r.frames, 0, "\(what): the gesture drew frames", file: file, line: line)
    XCTAssertLessThanOrEqual(r.worstMs, frameBudgetMs, "\(what): worst gap between frames \(r.worstMs) ms, budget \(frameBudgetMs) (\(r.raw))", file: file, line: line)
    XCTAssertLessThanOrEqual(r.workMs, workBudgetMs, "\(what): worst frame CPU time \(r.workMs) ms, budget \(workBudgetMs) (\(r.raw))", file: file, line: line)
  }

  /// One finger down, moving to `to` over `duration`, resting `rest` seconds, lifting: a drag with
  /// no flick (the finger is still when it lifts).
  func slowDrag(from: CGPoint, to: CGPoint, duration: TimeInterval = 0.7, rest: TimeInterval = 0.25, settle: TimeInterval = 0.6) {
    var f = MultiTouch.Finger(start: from, lift: 0)
    f.move(to: to, over: duration)
    f.hold(until: duration + rest)
    MultiTouch.perform([f], settle: settle)
  }

  func near(_ a: Double, _ b: Double, _ tolerance: Double, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a, b, accuracy: tolerance, message, file: file, line: line)
  }
}
