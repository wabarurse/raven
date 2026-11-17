import XCTest

/// The trash, end to end (raven's trash section, for notebooks): "move to
/// trash" from a card's menu takes the notebook out of the library and into
/// the trash (header icon "trash (N)" → title "trash", back arrow "back to
/// files"), where it shows its cover and deletion date; restore puts it back
/// in the library; delete forever (confirmed) and empty trash (confirmed)
/// remove it for good. All of it survives a relaunch. The server is a closed
/// loopback port, so the tombstone outbox (`outbox-readout`) shows what the
/// next push would send.
final class TrashTests: XCTestCase {
  private func launch(reset: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1"] + (reset ? ["-RAVENH_RESET", "1"] : [])
    app.launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    return app
  }

  private func rows(_ app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "notebook-row")
  }

  private func trashRows(_ app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "trash-row")
  }

  private func waitFor(_ format: String, _ args: [Any], _ object: Any, timeout: TimeInterval = 5) {
    expectation(for: NSPredicate(format: format, argumentArray: args), evaluatedWith: object)
    waitForExpectations(timeout: timeout)
  }

  private func createNotebook(_ app: XCUIApplication, expectCount: Int) {
    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.buttons["create-button"].waitForExistence(timeout: 5))
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["back-button"].waitForExistence(timeout: 10))
    app.buttons["back-button"].tap()
    waitFor("count == %d", [expectCount], rows(app))
  }

  private func moveToTrash(_ app: XCUIApplication, _ title: String) {
    app.buttons.matching(identifier: "notebook-row-more").matching(NSPredicate(format: "label == %@", "more actions for \(title)")).firstMatch.tap()
    let menu = app.descendants(matching: .any).matching(identifier: "menu").firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    menu.buttons["move to trash"].tap()
  }

  private func openTrash(_ app: XCUIApplication) {
    app.buttons["trash-button"].tap()
    waitFor("label == %@", ["trash"], app.staticTexts["pane-title"])
    XCTAssertTrue(app.buttons["back to files"].exists)
  }

  private func confirm(_ app: XCUIApplication, title: String, button: String) {
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3), "\(title) asks first")
    XCTAssertTrue(sheet.staticTexts[title].exists)
    sheet.buttons[button].tap()
    waitFor("exists == false", [], sheet)
  }

  func testTrashRestoreDeleteForeverEmptyTrashAndRelaunch() throws {
    continueAfterFailure = false
    let app = launch(reset: true)
    XCTAssertEqual(app.buttons["trash-button"].label, "trash (0)")
    createNotebook(app, expectCount: 1)
    createNotebook(app, expectCount: 2)
    createNotebook(app, expectCount: 3)

    // Delete → it leaves the library and appears in the trash with its date.
    moveToTrash(app, "new hnote (2)")
    waitFor("count == 2", [], rows(app))
    XCTAssertFalse(rows(app).matching(NSPredicate(format: "label == %@", "new hnote (2)")).firstMatch.exists)
    waitFor("label == %@", ["trash (1)"], app.buttons["trash-button"])
    openTrash(app)
    waitFor("count == 1", [], trashRows(app))
    let trashed = trashRows(app).firstMatch
    XCTAssertEqual(trashed.label, "new hnote (2)")
    XCTAssertTrue((trashed.value as? String)?.hasPrefix("deleted ") == true, "deletion date: \(String(describing: trashed.value))")
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "deleted ")).firstMatch.exists)
    XCTAssertEqual(rows(app).count, 0, "the trash lists only trashed notebooks")

    // Restore → back in the library.
    app.buttons["restore new hnote (2)"].tap()
    waitFor("count == 0", [], trashRows(app))
    XCTAssertTrue(app.staticTexts["nothing in trash."].waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["empty-trash-button"].exists, "nothing to empty")
    app.buttons["back to files"].tap()
    waitFor("count == 3", [], rows(app))
    XCTAssertTrue(rows(app).matching(NSPredicate(format: "label == %@", "new hnote (2)")).firstMatch.exists)
    XCTAssertEqual(app.buttons["trash-button"].label, "trash (0)")
    // The restored notebook opens again.
    rows(app).matching(NSPredicate(format: "label == %@", "new hnote (2)")).firstMatch.tap()
    XCTAssertTrue(app.buttons["back-button"].waitForExistence(timeout: 10))
    app.buttons["back-button"].tap()
    waitFor("count == 3", [], rows(app))

    // Delete forever → confirm → gone from the trash and the library.
    moveToTrash(app, "new hnote (1)")
    moveToTrash(app, "new hnote (3)")
    waitFor("count == 1", [], rows(app))
    waitFor("label == %@", ["trash (2)"], app.buttons["trash-button"])
    openTrash(app)
    waitFor("count == 2", [], trashRows(app))
    app.buttons["delete forever new hnote (1)"].tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3))
    XCTAssertEqual(trashRows(app).count, 2, "nothing goes before confirming")
    confirm(app, title: "delete forever", button: "delete forever")
    waitFor("count == 1", [], trashRows(app))
    XCTAssertEqual(trashRows(app).firstMatch.label, "new hnote (3)")

    // Relaunch: the trash and the library are as we left them.
    app.terminate()
    let again = launch(reset: false)
    waitFor("count == 1", [], rows(again))
    XCTAssertEqual(rows(again).firstMatch.label, "new hnote (2)")
    XCTAssertEqual(again.buttons["trash-button"].label, "trash (1)")
    openTrash(again)
    waitFor("count == 1", [], trashRows(again))
    XCTAssertEqual(trashRows(again).firstMatch.label, "new hnote (3)")

    // Empty trash → confirm → nothing in trash, and still so after a relaunch.
    again.buttons["empty-trash-button"].tap()
    confirm(again, title: "empty trash", button: "empty trash")
    waitFor("count == 0", [], trashRows(again))
    XCTAssertTrue(again.staticTexts["nothing in trash."].exists)
    again.buttons["back to files"].tap()
    waitFor("count == 1", [], rows(again))
    // Both deletions wait in the outbox (the push to the closed port failed).
    waitFor("label == %@", ["bookmarks 0 · tombstones 2"], again.staticTexts["outbox-readout"], timeout: 10)

    again.terminate()
    let third = launch(reset: false)
    waitFor("count == 1", [], rows(third))
    XCTAssertEqual(rows(third).firstMatch.label, "new hnote (2)")
    XCTAssertEqual(third.buttons["trash-button"].label, "trash (0)")
  }

  /// A notebook open in a tab closes when it is moved to the trash, and does
  /// not come back as a tab when restored.
  func testTrashingAnOpenNotebookClosesItsTab() throws {
    continueAfterFailure = false
    let app = launch(reset: true)
    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.buttons["create-button"].waitForExistence(timeout: 5))
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["back-button"].waitForExistence(timeout: 10))
    app.buttons["back-button"].tap()
    let tabs = app.buttons.matching(identifier: "notebook-tab")
    waitFor("count == 1", [], tabs)
    moveToTrash(app, "new hnote (1)")
    waitFor("count == 0", [], tabs)
    openTrash(app)
    app.buttons["restore new hnote (1)"].tap()
    app.buttons["back to files"].tap()
    waitFor("count == 1", [], rows(app))
    XCTAssertEqual(tabs.count, 0)
  }
}
