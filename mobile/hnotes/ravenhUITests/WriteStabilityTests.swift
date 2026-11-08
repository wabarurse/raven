import XCTest

/// "Every time I write, the note's contents flash": writing → debounced local
/// save → list/preview refresh → (failed) push must never re-render the page.
/// A PencilKit page re-renders wholesale in exactly two ways — its drawing is
/// replaced programmatically (`reloads=` in the gesture readout:
/// `HnotePageView.drawingReloadCount`) or its canvas leaves and re-enters a
/// window, e.g. a SwiftUI re-mount (`mounts=`). Both must stay put across
/// several write/save/push cycles.
final class WriteStabilityTests: XCTestCase {
  private func counters(_ app: XCUIApplication) -> (reloads: Int, mounts: Int, strokes: Int)? {
    let label = app.staticTexts["gesture-readout"].label
    var values: [String: Int] = [:]
    for part in label.split(separator: " ") {
      let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
      if kv.count == 2, let n = Int(kv[1]) { values[kv[0]] = n }
    }
    guard let reloads = values["reloads"], let mounts = values["mounts"], let strokes = values["strokes"] else { return nil }
    return (reloads, mounts, strokes)
  }

  private func waitForCounters(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 10, _ ok: ((reloads: Int, mounts: Int, strokes: Int)) -> Bool) -> (reloads: Int, mounts: Int, strokes: Int)? {
    let deadline = Date().addingTimeInterval(timeout)
    var last = counters(app)
    while Date() < deadline {
      if let c = last, ok(c) { return c }
      Thread.sleep(forTimeInterval: 0.25)
      last = counters(app)
    }
    XCTFail("\(what): \(app.staticTexts["gesture-readout"].label)")
    return nil
  }

  func testWritingAndSavingNeverReRendersThePage() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1"]
    app.launch()
    XCTAssertTrue(app.buttons["new-notebook-button"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    let ink = app.buttons["test-ink-button"]
    XCTAssertTrue(ink.waitForExistence(timeout: 10))

    guard let start = waitForCounters(app, "the readout reports the page's counters", { $0.mounts >= 1 }) else { return }
    let saved = app.descendants(matching: .any).matching(identifier: "save-state").firstMatch
    for round in 1...3 {
      ink.tap()
      guard waitForCounters(app, "stroke \(round) lands", { $0.strokes >= start.strokes + round }) != nil else { return }
      // The debounced save runs (export, preview, repo write, list refresh, push schedule).
      expectation(for: NSPredicate(format: "label == %@", "saved"), evaluatedWith: saved)
      waitForExpectations(timeout: 10)
    }
    // Past the push debounce: the (refused) push and its status change land too.
    Thread.sleep(forTimeInterval: 6.5)
    guard let end = counters(app) else { return XCTFail("no readout") }
    XCTAssertEqual(end.strokes, start.strokes + 3)
    XCTAssertEqual(end.reloads, start.reloads, "writing/saving replaced the page's drawing (a full re-render): \(app.staticTexts["gesture-readout"].label)")
    XCTAssertEqual(end.mounts, start.mounts, "writing/saving re-mounted the canvas (a full re-render): \(app.staticTexts["gesture-readout"].label)")
  }
}
