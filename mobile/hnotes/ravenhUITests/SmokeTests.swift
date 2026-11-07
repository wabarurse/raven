import XCTest

/// Simulator smoke test: launch empty, create a notebook, put ink on the
/// page, relaunch, and find the notebook (with its saved preview) again.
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
    XCTAssertTrue(app.navigationBars["ravenh"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "notebook-row").count, 0)

    app.buttons["new-notebook-button"].tap()
    // The sheet opens at the medium detent; the create row is below the fold
    // on a phone, so scroll it into the accessibility tree first.
    XCTAssertTrue(app.navigationBars["new"].waitForExistence(timeout: 5))
    let create = app.buttons["create-button"]
    for _ in 0..<4 where !create.exists { app.swipeUp() }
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
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let row = app.descendants(matching: .any).matching(identifier: "notebook-row").firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertEqual(row.value as? String, "has ink")

    // Relaunch without the reset flag: still there, still with its ink.
    app.terminate()
    app = launch(reset: false)
    let again = app.descendants(matching: .any).matching(identifier: "notebook-row")
    XCTAssertTrue(again.firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(again.count, 1)
    XCTAssertEqual(again.firstMatch.value as? String, "has ink")
    XCTAssertTrue(app.staticTexts["new hnote (1)"].exists)
  }

  func testSettingsShowsPinnedServerAndSyncStatus() throws {
    let app = launch(reset: true)
    XCTAssertTrue(app.navigationBars["ravenh"].waitForExistence(timeout: 10))
    app.buttons["settings-button"].tap()
    XCTAssertTrue(app.navigationBars["settings"].waitForExistence(timeout: 5))
    // LabeledContent reads as "server, <url>".
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "http://127.0.0.1:1")).firstMatch.exists)
    app.buttons["sync-now-button"].tap()
    let status = app.descendants(matching: .any).matching(identifier: "sync-status").firstMatch
    let failed = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "failed", "failed")
    expectation(for: failed, evaluatedWith: status)
    waitForExpectations(timeout: 15)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "sync-error").firstMatch.exists)
  }
}
