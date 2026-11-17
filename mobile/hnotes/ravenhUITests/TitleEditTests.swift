import XCTest

/// "Changing the title of the note is really glitchy." Renaming in the
/// notebook header must feel native: fast typing (with deletes and retyping
/// mid-word) lands exactly, nothing commits or rebuilds per keystroke (the tab
/// keeps the old name until the edit ends; the canvas is neither re-mounted
/// nor re-rendered — the WriteStabilityTests probes), and the edit ends — and
/// is kept — on return, on a tap on the canvas (which must not ink a dot), and
/// on leaving for the library. The header, tab and list row show the new name,
/// and it survives a relaunch. A cleared field keeps the current name.
final class TitleEditTests: XCTestCase {
  private func launch(reset: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1"] + (reset ? ["-RAVENH_RESET", "1"] : [])
    app.launch()
    return app
  }

  private func counters(_ app: XCUIApplication) -> (reloads: Int, mounts: Int, strokes: Int)? {
    var values: [String: Int] = [:]
    for part in app.staticTexts["gesture-readout"].label.split(separator: " ") {
      let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
      if kv.count == 2, let n = Int(kv[1]) { values[kv[0]] = n }
    }
    guard let reloads = values["reloads"], let mounts = values["mounts"], let strokes = values["strokes"] else { return nil }
    return (reloads, mounts, strokes)
  }

  private func waitFor(_ format: String, _ args: [Any], _ object: Any, timeout: TimeInterval = 5) {
    expectation(for: NSPredicate(format: format, argumentArray: args), evaluatedWith: object)
    waitForExpectations(timeout: timeout)
  }

  private func header(_ app: XCUIApplication) -> XCUIElement { app.buttons["hnote-title"] }
  private func field(_ app: XCUIApplication) -> XCUIElement { app.textFields["notebook title"] }
  private func tab(_ app: XCUIApplication) -> XCUIElement { app.buttons.matching(identifier: "notebook-tab").firstMatch }
  private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "notebook-row").matching(NSPredicate(format: "label == %@", title)).firstMatch
  }
  private func delete(_ n: Int) -> String { String(repeating: XCUIKeyboardKey.delete.rawValue, count: n) }

  /// Taps the header title and waits for the focused field.
  private func beginRename(_ app: XCUIApplication) {
    header(app).tap()
    XCTAssertTrue(field(app).waitForExistence(timeout: 3))
    waitFor("hasKeyboardFocus == true", [], field(app))
  }

  func testRenamingIsSmoothCommitsEverywhereAndPersists() throws {
    continueAfterFailure = false
    var app = launch(reset: true)
    XCTAssertTrue(app.buttons["new-notebook-button"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    let ink = app.buttons["test-ink-button"]
    XCTAssertTrue(ink.waitForExistence(timeout: 10))
    ink.tap()
    waitFor("label == %@", ["saved"], app.descendants(matching: .any).matching(identifier: "save-state").firstMatch, timeout: 10)
    Thread.sleep(forTimeInterval: 0.5)
    guard let start = counters(app), start.mounts >= 1, start.strokes == 1 else {
      return XCTFail("no page counters: \(app.staticTexts["gesture-readout"].label)")
    }
    XCTAssertEqual(tab(app).label, "new hnote (1)")

    // 1. Type fast — including deleting and retyping mid-word — then return.
    beginRename(app)
    XCTAssertEqual(field(app).value as? String, "new hnote (1)", "the field opens on the current title")
    field(app).typeText(delete(20) + "meetimg" + delete(2) + "ng nites" + delete(4) + "otes")
    XCTAssertEqual(field(app).value as? String, "meeting notes", "a keystroke was dropped, reordered or reverted")
    XCTAssertEqual(tab(app).label, "new hnote (1)", "the tab strip changed while typing (a per-keystroke commit)")
    XCTAssertFalse(header(app).exists, "the field closed while typing")
    field(app).typeText("\n")
    waitFor("value == %@", ["meeting notes"], header(app))
    XCTAssertFalse(field(app).exists)
    XCTAssertEqual(app.keyboards.count, 0, "return leaves the keyboard up")
    waitFor("label == %@", ["meeting notes"], tab(app))

    // 2. A tap on the canvas ends the edit and keeps it — without inking a dot.
    beginRename(app)
    field(app).typeText(" 2")
    app.otherElements["hnote-canvas"].firstMatch.tap()
    waitFor("value == %@", ["meeting notes 2"], header(app))
    XCTAssertEqual(app.keyboards.count, 0)
    waitFor("label == %@", ["meeting notes 2"], tab(app))

    // 3. A cleared field keeps the current name.
    beginRename(app)
    field(app).typeText(delete(30) + "\n")
    waitFor("value == %@", ["meeting notes 2"], header(app))

    // None of it touched the canvas: same mount, no drawing reload, no stray stroke.
    Thread.sleep(forTimeInterval: 0.5)
    guard let end = counters(app) else { return XCTFail("no readout") }
    XCTAssertEqual(end.mounts, start.mounts, "renaming re-mounted the canvas: \(app.staticTexts["gesture-readout"].label)")
    XCTAssertEqual(end.reloads, start.reloads, "renaming re-rendered the page's drawing: \(app.staticTexts["gesture-readout"].label)")
    XCTAssertEqual(end.strokes, start.strokes, "the tap that ended the rename inked the page")

    // 4. Leaving for the library with the field open keeps the edit; the row shows it.
    beginRename(app)
    field(app).typeText(delete(2) + " (week 3)")
    app.buttons["library-tab"].tap()
    XCTAssertTrue(row(app, "meeting notes (week 3)").waitForExistence(timeout: 5), "the list row lost the rename")
    XCTAssertEqual(tab(app).label, "meeting notes (week 3)")

    // 5. Persisted: header, tab and row after a relaunch.
    app.terminate()
    app = launch(reset: false)
    XCTAssertTrue(app.buttons["library-tab"].waitForExistence(timeout: 10))
    XCTAssertEqual(tab(app).label, "meeting notes (week 3)")
    app.buttons["library-tab"].tap()
    XCTAssertTrue(row(app, "meeting notes (week 3)").waitForExistence(timeout: 5))
    tab(app).tap()
    XCTAssertTrue(header(app).waitForExistence(timeout: 10))
    XCTAssertEqual(header(app).value as? String, "meeting notes (week 3)")
  }
}
