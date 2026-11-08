import XCTest

/// Open notebooks as tabs (GoodNotes' document tabs): opening two notebooks
/// gives two tabs, a tab switches the notebook in front, × closes one (the
/// neighbour comes forward), the library button keeps the tabs, and a
/// relaunch restores the open tabs and the front one. Same closed loopback
/// server as the smoke tests.
final class TabsTests: XCTestCase {
  private func launch(reset: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1"] + (reset ? ["-RAVENH_RESET", "1"] : [])
    app.launch()
    return app
  }

  private func tabs(_ app: XCUIApplication) -> XCUIElementQuery { app.buttons.matching(identifier: "notebook-tab") }

  private func activeTab(_ app: XCUIApplication) -> XCUIElement {
    tabs(app).matching(NSPredicate(format: "value == %@", "active")).firstMatch
  }

  private func title(_ app: XCUIApplication) -> String { (app.buttons["hnote-title"].value as? String) ?? "" }

  private func waitFor(_ format: String, _ args: [Any], _ object: Any, timeout: TimeInterval = 5) {
    expectation(for: NSPredicate(format: format, argumentArray: args), evaluatedWith: object)
    waitForExpectations(timeout: timeout)
  }

  private func createNotebook(_ app: XCUIApplication) {
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    XCTAssertTrue(app.buttons["hnote-title"].waitForExistence(timeout: 10))
  }

  func testOpenTwoSwitchCloseAndRelaunchRestores() throws {
    continueAfterFailure = false
    var app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["library-tab"].exists, "no strip until a notebook is open")

    // Open two: each new notebook opens in its own tab, in front.
    createNotebook(app)
    XCTAssertEqual(title(app), "new hnote (1)")
    XCTAssertEqual(tabs(app).count, 1)
    app.buttons["library-tab"].tap()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 5))
    XCTAssertEqual(tabs(app).count, 1, "going to the library keeps the tab")
    createNotebook(app)
    XCTAssertEqual(title(app), "new hnote (2)")
    XCTAssertEqual(tabs(app).count, 2)
    XCTAssertEqual(activeTab(app).label, "new hnote (2)")

    // Switch: tap the first tab → its notebook is in front.
    tabs(app).matching(NSPredicate(format: "label == %@", "new hnote (1)")).firstMatch.tap()
    waitFor("value == %@", ["new hnote (1)"], app.buttons["hnote-title"])
    XCTAssertEqual(activeTab(app).label, "new hnote (1)")

    // Back (header) shows the library; the tabs stay; a row reopens its tab, not a new one.
    app.buttons["back-button"].tap()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 5))
    XCTAssertEqual(tabs(app).count, 2)
    app.descendants(matching: .any).matching(identifier: "notebook-row").matching(NSPredicate(format: "label == %@", "new hnote (2)")).firstMatch.tap()
    waitFor("value == %@", ["new hnote (2)"], app.buttons["hnote-title"])
    XCTAssertEqual(tabs(app).count, 2)

    // Close the front tab: the remaining one comes forward.
    app.buttons["close new hnote (2)"].tap()
    waitFor("count == 1", [], tabs(app))
    waitFor("value == %@", ["new hnote (1)"], app.buttons["hnote-title"])

    // Reopen (2) from the library so two tabs are open, (1) in front, then relaunch.
    app.buttons["library-tab"].tap()
    app.descendants(matching: .any).matching(identifier: "notebook-row").matching(NSPredicate(format: "label == %@", "new hnote (2)")).firstMatch.tap()
    waitFor("count == 2", [], tabs(app))
    tabs(app).matching(NSPredicate(format: "label == %@", "new hnote (1)")).firstMatch.tap()
    waitFor("value == %@", ["new hnote (1)"], app.buttons["hnote-title"])

    app.terminate()
    app = launch(reset: false)
    XCTAssertTrue(app.buttons["hnote-title"].waitForExistence(timeout: 10), "the front tab's notebook reopens")
    XCTAssertEqual(title(app), "new hnote (1)")
    XCTAssertEqual(tabs(app).count, 2)
    XCTAssertEqual(tabs(app).element(boundBy: 0).label, "new hnote (1)")
    XCTAssertEqual(tabs(app).element(boundBy: 1).label, "new hnote (2)")
    XCTAssertEqual(activeTab(app).label, "new hnote (1)")

    // Closing every tab leaves the library and no strip.
    app.buttons["close new hnote (1)"].tap()
    waitFor("value == %@", ["new hnote (2)"], app.buttons["hnote-title"])
    app.buttons["close new hnote (2)"].tap()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["library-tab"].exists)
  }

  /// Deleting a notebook from the library closes its tab.
  func testDeletingANotebookClosesItsTab() throws {
    continueAfterFailure = false
    let app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    createNotebook(app)
    app.buttons["back-button"].tap()
    let row = app.descendants(matching: .any).matching(identifier: "notebook-row").firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertEqual(tabs(app).count, 1)
    row.press(forDuration: 0.8)
    let menu = app.descendants(matching: .any).matching(identifier: "menu").firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    menu.buttons["delete"].tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3))
    sheet.buttons["delete"].tap()
    waitFor("count == 0", [], tabs(app))
    XCTAssertFalse(app.buttons["library-tab"].exists)
  }
}
