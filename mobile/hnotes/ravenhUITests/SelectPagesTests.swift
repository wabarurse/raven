import XCTest

/// The page manager and its "select pages" mode (GoodNotes' sheet): the grid
/// shows every page numbered, the current one marked; "select" switches the
/// header to select all · select pages · done and shows the action row;
/// the row is exactly copy · export · move · trash (no rotate / mark as seen),
/// evenly spread; pages multi-select; copy duplicates, trash deletes after
/// confirming; a tap in browse mode opens that page.
final class SelectPagesTests: XCTestCase {
  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1"]
    app.launch()
    return app
  }

  private func waitFor(_ format: String, _ args: [Any], _ object: Any, timeout: TimeInterval = 5) {
    expectation(for: NSPredicate(format: format, argumentArray: args), evaluatedWith: object)
    waitForExpectations(timeout: timeout)
  }

  private func thumbs(_ app: XCUIApplication) -> XCUIElementQuery { app.buttons.matching(identifier: "page-thumb") }

  private func addPage(_ app: XCUIApplication) {
    app.buttons["add page"].tap()
    XCTAssertTrue(app.buttons["grid dark"].waitForExistence(timeout: 5))
    app.buttons["grid dark"].tap()
  }

  func testSelectPagesSheet() throws {
    continueAfterFailure = false
    let app = launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.buttons["create-button"].waitForExistence(timeout: 5))
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))
    addPage(app)
    let pagesButton = app.buttons["pages-button"]
    waitFor("value == %@", ["page 2 of 2"], pagesButton)
    addPage(app)
    waitFor("value == %@", ["page 3 of 3"], pagesButton)

    // Browse: three numbered thumbnails, the current (last added) one marked.
    pagesButton.tap()
    let title = app.staticTexts["page-manager-title"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.label, "pages")
    waitFor("count == 3", [], thumbs(app))
    XCTAssertEqual(app.buttons["page 3"].value as? String, "current page")
    XCTAssertFalse(app.buttons["page-action-copy"].exists, "no action row until selecting")

    // Select mode: GoodNotes' header and action row.
    app.buttons["select"].tap()
    waitFor("label == %@", ["select pages"], title)
    XCTAssertTrue(app.buttons["select-all-button"].exists)
    XCTAssertTrue(app.buttons["done"].exists)
    let actions = ["copy", "export", "move", "trash"]
    let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "page-action-"))
    XCTAssertEqual(row.count, actions.count, "the action row is copy, export, move, trash and nothing else")
    var frames: [CGRect] = []
    for action in actions {
      let button = app.buttons["page-action-\(action)"]
      XCTAssertTrue(button.exists, action)
      XCTAssertFalse(button.isEnabled, "\(action) is disabled with nothing selected")
      frames.append(button.frame)
    }
    // Evenly laid out: equal widths, left to right in order, on one line.
    for (a, b) in zip(frames, frames.dropFirst()) {
      XCTAssertEqual(a.width, b.width, accuracy: 1, "action buttons share the row equally")
      XCTAssertEqual(a.midY, b.midY, accuracy: 1, "one row")
      XCTAssertLessThan(a.maxX, b.minX + 1, "in order, not overlapping")
    }

    // Multi-select.
    app.buttons["page 1"].tap()
    app.buttons["page 2"].tap()
    XCTAssertTrue(app.buttons["page 1"].isSelected)
    XCTAssertTrue(app.buttons["page 2"].isSelected)
    XCTAssertFalse(app.buttons["page 3"].isSelected)
    XCTAssertTrue(app.buttons["page-action-copy"].isEnabled)
    XCTAssertTrue(app.buttons["page-action-export"].isEnabled)
    XCTAssertTrue(app.buttons["page-action-trash"].isEnabled)
    XCTAssertFalse(app.buttons["page-action-move"].isEnabled, "no other notebook to move to")
    app.buttons["page 2"].tap()
    XCTAssertFalse(app.buttons["page 2"].isSelected, "a second tap deselects")

    // Select all ↔ deselect all.
    app.buttons["select-all-button"].tap()
    for n in 1...3 { XCTAssertTrue(app.buttons["page \(n)"].isSelected) }
    XCTAssertEqual(app.buttons["select-all-button"].label, "deselect all")
    app.buttons["select-all-button"].tap()
    for n in 1...3 { XCTAssertFalse(app.buttons["page \(n)"].isSelected) }

    // Copy page 1 → four pages, selection cleared.
    app.buttons["page 1"].tap()
    app.buttons["page-action-copy"].tap()
    waitFor("count == 4", [], thumbs(app))
    XCTAssertFalse(app.buttons["page 1"].isSelected)

    // Trash two pages: asks first, then they are gone.
    app.buttons["page 1"].tap()
    app.buttons["page 2"].tap()
    app.buttons["page-action-trash"].tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3), "trash asks for confirmation")
    XCTAssertEqual(thumbs(app).count, 4, "nothing is deleted before confirming")
    sheet.buttons["delete"].tap()
    waitFor("count == 2", [], thumbs(app))

    // Done → browse; a tap opens that page and closes the manager.
    app.buttons["done"].tap()
    waitFor("label == %@", ["pages"], title)
    app.buttons["page 1"].tap()
    waitFor("exists == false", [], title)
    waitFor("value == %@", ["page 1 of 2"], pagesButton)
  }
}
