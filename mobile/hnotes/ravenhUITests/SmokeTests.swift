import XCTest

/// Simulator smoke test: launch empty, create a notebook, put ink on the
/// page, relaunch, and find the notebook (its card showing page 1 as the
/// cover) again.
/// The server is pinned to a closed loopback port so no request can leave
/// the machine; sync failing is expected and must not get in the way.
final class SmokeTests: XCTestCase {
  private func launch(reset: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1"] + (reset ? ["-RAVENH_RESET", "1"] : [])
    app.launch()
    return app
  }

  func testCreateDrawRelaunchPersists() throws {
    continueAfterFailure = false
    var app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "notebook-row").count, 0)

    app.buttons["new-notebook-button"].tap()
    // The create sheet (raven's bottom sheet): its rows are all on screen.
    XCTAssertTrue(app.staticTexts["new handwritten note"].waitForExistence(timeout: 5))
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()

    // The notebook screen is up once the canvas and its test hook render.
    let ink = app.buttons["test-ink-button"]
    XCTAssertTrue(ink.waitForExistence(timeout: 10))
    XCTAssertTrue(app.otherElements["hnote-canvas"].exists || app.descendants(matching: .any)["hnote-canvas"].exists)
    ink.tap()
    // Debounced local save: "saving…" then "saved" (never "save failed").
    let saved = app.descendants(matching: .any).matching(identifier: "save-state").firstMatch
    let settled = NSPredicate(format: "label == %@", "saved")
    expectation(for: settled, evaluatedWith: saved)
    waitForExpectations(timeout: 10)
    // Undo is enabled only when a stroke really reached the PencilKit canvas.
    XCTAssertTrue(app.buttons["undo"].isEnabled)

    // Back to the list: the new notebook is there with a preview.
    app.buttons["back-button"].tap()
    // The card's cover is page 1's preview (decoded off-main, cached), not
    // the template placeholder.
    let row = app.descendants(matching: .any).matching(identifier: "notebook-row").firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    expectation(for: NSPredicate(format: "value == %@", "has ink, cover"), evaluatedWith: row)
    waitForExpectations(timeout: 10)

    // Relaunch without the reset flag: still there, still with its ink.
    app.terminate()
    app = launch(reset: false)
    let again = app.descendants(matching: .any).matching(identifier: "notebook-row")
    XCTAssertTrue(again.firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(again.count, 1)
    expectation(for: NSPredicate(format: "value == %@", "has ink, cover"), evaluatedWith: again.firstMatch)
    waitForExpectations(timeout: 10)
    XCTAssertEqual(again.firstMatch.label, "new hnote (1)")
  }

  /// An infinite note: pan away from the ink, close, reopen (and relaunch) →
  /// the same viewport, not the origin; "jump to content" brings the ink back
  /// on screen. The viewport readout is a UI-test-only label (XCUITest cannot
  /// see inside PencilKit).
  func testInfiniteNoteRemembersViewportAndJumpsToContent() throws {
    continueAfterFailure = false
    var app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.staticTexts["new handwritten note"].waitForExistence(timeout: 5))
    let toggle = app.descendants(matching: .any).matching(identifier: "infinite-toggle").firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
    // The toggle row (raven's `.mobile-toggle-row`) is one button whose value is on/off.
    toggle.tap()
    expectation(for: NSPredicate(format: "value == %@", "on"), evaluatedWith: toggle)
    waitForExpectations(timeout: 2)
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()

    let ink = app.buttons["test-ink-button"]
    XCTAssertTrue(ink.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["jump-to-content-button"].exists, "infinite notes get the jump action")
    ink.tap()
    let readout = app.staticTexts["viewport-readout"]
    func waitForReadout(_ predicate: String, _ argument: String, timeout: TimeInterval = 10) {
      expectation(for: NSPredicate(format: predicate, argument), evaluatedWith: readout)
      waitForExpectations(timeout: timeout)
    }
    waitForReadout("label CONTAINS %@", "content visible")
    let home = try XCTUnwrap(readout.label.split(separator: " — ").first.map(String.init))

    // Pan far enough that the ink is off screen; the readout follows.
    app.buttons["test-pan-button"].tap()
    waitForReadout("label CONTAINS %@", "content off screen")
    let away = try XCTUnwrap(readout.label.split(separator: " — ").first.map(String.init))
    XCTAssertNotEqual(away, home)

    // Close and reopen: the same viewport, still looking away from the ink.
    app.buttons["back-button"].tap()
    let row = app.descendants(matching: .any).matching(identifier: "notebook-row").firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    row.tap()
    XCTAssertTrue(readout.waitForExistence(timeout: 10))
    waitForReadout("label CONTAINS %@", "content off screen")
    XCTAssertEqual(readout.label.split(separator: " — ").first.map(String.init), away, "reopened at the remembered viewport, not the origin")

    // Relaunch (no reset): the notebook was the front tab, so it reopens by
    // itself — at the remembered viewport, across launches too.
    app.terminate()
    app = launch(reset: false)
    let readoutAgain = app.staticTexts["viewport-readout"]
    XCTAssertTrue(readoutAgain.waitForExistence(timeout: 10))
    expectation(for: NSPredicate(format: "label CONTAINS %@", "content off screen"), evaluatedWith: readoutAgain)
    waitForExpectations(timeout: 10)
    XCTAssertEqual(readoutAgain.label.split(separator: " — ").first.map(String.init), away)

    // Jump to content: the ink's bounding box is on screen again.
    app.buttons["jump-to-content-button"].tap()
    expectation(for: NSPredicate(format: "label CONTAINS %@", "content visible"), evaluatedWith: readoutAgain)
    waitForExpectations(timeout: 10)
    XCTAssertNotEqual(readoutAgain.label.split(separator: " — ").first.map(String.init), away)
  }

  func testSettingsShowsPinnedServerAndSyncStatus() throws {
    let app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["settings-button"].tap()
    XCTAssertTrue(app.buttons["sync-now-button"].waitForExistence(timeout: 5))
    // The pinned server is shown read-only.
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "http://127.0.0.1:1")).firstMatch.exists)
    app.buttons["sync-now-button"].tap()
    let status = app.descendants(matching: .any).matching(identifier: "sync-status").firstMatch
    let failed = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "failed", "failed")
    expectation(for: failed, evaluatedWith: status)
    waitForExpectations(timeout: 15)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "sync-error").firstMatch.exists)
  }

  func testApiTokenIsKeptInSettingsAcrossRelaunch() throws {
    var app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["settings-button"].tap()
    XCTAssertTrue(app.buttons["sync-now-button"].waitForExistence(timeout: 5))
    let stored = app.descendants(matching: .any).matching(identifier: "api-token-stored").firstMatch
    XCTAssertTrue(stored.waitForExistence(timeout: 5))
    XCTAssertTrue((stored.label + (stored.value as? String ?? "")).contains("no token stored on this device"))
    let field = app.secureTextFields["api-token-field"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("ui-test-token")
    app.buttons["save-token-button"].tap()
    let saved = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "a token is stored on this device", "a token is stored on this device")
    expectation(for: saved, evaluatedWith: stored)
    waitForExpectations(timeout: 5)

    // Keychain-backed: a relaunch (without reset) still has it; reset clears it.
    app.terminate()
    app = launch(reset: false)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["settings-button"].tap()
    let again = app.descendants(matching: .any).matching(identifier: "api-token-stored").firstMatch
    XCTAssertTrue(again.waitForExistence(timeout: 5))
    XCTAssertTrue((again.label + (again.value as? String ?? "")).contains("a token is stored on this device"))
    XCTAssertTrue(app.buttons["clear-token-button"].exists)
    XCTAssertTrue(app.buttons["clear-token-button"].isEnabled)
  }
}
