import XCTest

/// Row actions on the notebook list (the raven Handwritten tab's long-press
/// menu, mobile/raven/src/lib/longPress.ts, plus each card's visible ⋯
/// button): a steady ≥0.5 s press on a row opens
/// the anchored menu at that row — never the notebook — and its entries work:
/// bookmark flags the row and lists it under "bookmarks"; delete asks first,
/// then the row is gone. Both land in the sync outbox (`outbox-readout`, a
/// UI-test-only label: pending bookmark edits + tombstones), which is what the
/// next push sends — the server here is a closed loopback port, so the
/// outbox must still hold them after the automatic push attempt fails.
final class RowActionsTests: XCTestCase {
  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1"]
    app.launch()
    return app
  }

  private func rows(_ app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "notebook-row")
  }

  /// "+ new" → create → back: one more notebook in the list, no ink.
  private func createNotebook(_ app: XCUIApplication, expectCount: Int) {
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    XCTAssertTrue(app.buttons["back-button"].waitForExistence(timeout: 10))
    app.buttons["back-button"].tap()
    expectation(for: NSPredicate(format: "count == %d", expectCount), evaluatedWith: rows(app))
    waitForExpectations(timeout: 5)
  }

  private func waitForOutbox(_ app: XCUIApplication, _ expected: String) {
    let readout = app.staticTexts["outbox-readout"]
    expectation(for: NSPredicate(format: "label == %@", expected), evaluatedWith: readout)
    waitForExpectations(timeout: 10)
  }

  func testLongPressOpensRowMenuBookmarksAndDeletes() throws {
    continueAfterFailure = false
    let app = launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    createNotebook(app, expectCount: 1)
    createNotebook(app, expectCount: 2)
    waitForOutbox(app, "bookmarks 0 · tombstones 0")

    // Rows are newest first: (2) then (1).
    let first = rows(app).element(boundBy: 0)
    let second = rows(app).element(boundBy: 1)
    XCTAssertEqual(first.label, "new hnote (2)")
    XCTAssertEqual(second.label, "new hnote (1)")

    // Long-press the second row: the menu appears next to it, and the notebook
    // does NOT open (no back button / canvas).
    second.press(forDuration: 0.8)
    let menu = app.descendants(matching: .any).matching(identifier: "menu").firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 3), "long-press opens the row menu")
    XCTAssertFalse(app.buttons["back-button"].exists, "the long-press must not open the notebook")
    let rowFrame = second.frame
    let menuFrame = menu.frame
    XCTAssertTrue(menuFrame.minY >= rowFrame.minY - 300 && menuFrame.minY <= rowFrame.maxY + 300,
                  "menu is anchored at the row: menu \(menuFrame) row \(rowFrame)")
    XCTAssertTrue(app.windows.firstMatch.frame.contains(menuFrame), "menu is on screen: \(menuFrame)")
    XCTAssertTrue(menu.buttons["bookmark"].exists)
    XCTAssertTrue(menu.buttons["delete"].exists)

    // Bookmark: the row carries the flag, moves to the top (bookmarks sort
    // first) and the bookmarks section lists exactly it.
    menu.buttons["bookmark"].tap()
    XCTAssertFalse(menu.waitForExistence(timeout: 1), "menu closes after an action")
    let bookmarked = rows(app).matching(NSPredicate(format: "label == %@", "new hnote (1)")).firstMatch
    expectation(for: NSPredicate(format: "value BEGINSWITH %@", "bookmarked"), evaluatedWith: bookmarked)
    waitForExpectations(timeout: 5)
    XCTAssertEqual(rows(app).element(boundBy: 0).label, "new hnote (1)", "bookmarked rows sort first")
    XCTAssertFalse(app.buttons["back-button"].exists, "the lift after a long-press is not a tap on the row")
    waitForOutbox(app, "bookmarks 1 · tombstones 0")

    app.buttons["bookmarks"].tap()
    XCTAssertTrue(app.staticTexts["bookmarks"].waitForExistence(timeout: 3))
    expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: rows(app))
    waitForExpectations(timeout: 5)
    XCTAssertEqual(rows(app).firstMatch.label, "new hnote (1)")

    // Remove the bookmark from the bookmarks section: the row leaves it.
    rows(app).firstMatch.press(forDuration: 0.8)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    XCTAssertTrue(menu.buttons["remove bookmark"].exists)
    menu.buttons["remove bookmark"].tap()
    expectation(for: NSPredicate(format: "count == 0"), evaluatedWith: rows(app))
    waitForExpectations(timeout: 5)
    app.buttons["files"].tap()
    expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: rows(app))
    waitForExpectations(timeout: 5)

    // Delete: menu → "delete" → the confirmation sheet → "delete": the row is
    // gone and a tombstone waits in the outbox for the next push.
    let victim = rows(app).matching(NSPredicate(format: "label == %@", "new hnote (2)")).firstMatch
    victim.press(forDuration: 0.8)
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    menu.buttons["delete"].tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3), "delete asks for confirmation first")
    XCTAssertTrue(sheet.staticTexts["delete notebook"].exists)
    XCTAssertEqual(rows(app).count, 2, "nothing is deleted before confirming")
    sheet.buttons["delete"].tap()
    expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: rows(app))
    waitForExpectations(timeout: 5)
    XCTAssertEqual(rows(app).firstMatch.label, "new hnote (1)")
    waitForOutbox(app, "bookmarks 1 · tombstones 1")

    // A plain tap still opens the notebook.
    rows(app).firstMatch.tap()
    XCTAssertTrue(app.buttons["back-button"].waitForExistence(timeout: 10))
    app.buttons["back-button"].tap()

    // Relaunch without reset: the deletion stuck and the outbox is intact.
    app.terminate()
    let again = XCUIApplication()
    again.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1"]
    again.launch()
    XCTAssertTrue(rows(again).firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(rows(again).count, 1)
    XCTAssertEqual(rows(again).firstMatch.label, "new hnote (1)")
    waitForOutbox(again, "bookmarks 1 · tombstones 1")
  }

  /// The visible ⋯ on each card (the affordance that needs no hidden gesture)
  /// opens the same menu at the button — never the notebook — and its
  /// bookmark and delete behave exactly like the long-press menu's,
  /// outbox included.
  func testMoreButtonOpensRowMenuBookmarksAndDeletes() throws {
    continueAfterFailure = false
    let app = launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    createNotebook(app, expectCount: 1)
    createNotebook(app, expectCount: 2)
    waitForOutbox(app, "bookmarks 0 · tombstones 0")

    // One ⋯ per card, each its own button beside the card.
    let more = app.buttons.matching(identifier: "notebook-row-more")
    XCTAssertEqual(more.count, 2)
    XCTAssertEqual(more.element(boundBy: 1).label, "more actions for new hnote (1)")

    let menu = app.descendants(matching: .any).matching(identifier: "menu").firstMatch
    let button = more.element(boundBy: 1)
    let buttonFrame = button.frame
    button.tap()
    XCTAssertTrue(menu.waitForExistence(timeout: 3), "⋯ opens the row menu")
    XCTAssertFalse(app.buttons["back-button"].exists, "⋯ must not open the notebook")
    XCTAssertTrue(app.windows.firstMatch.frame.contains(menu.frame), "menu is on screen: \(menu.frame)")
    XCTAssertTrue(abs(menu.frame.minY - buttonFrame.maxY) < 300 || abs(menu.frame.maxY - buttonFrame.minY) < 300,
                  "menu is anchored at the ⋯: menu \(menu.frame) button \(buttonFrame)")
    XCTAssertTrue(menu.buttons["bookmark"].exists)
    XCTAssertTrue(menu.buttons["delete"].exists)

    // Bookmark through the ⋯.
    menu.buttons["bookmark"].tap()
    XCTAssertFalse(menu.waitForExistence(timeout: 1), "menu closes after an action")
    let bookmarked = rows(app).matching(NSPredicate(format: "label == %@", "new hnote (1)")).firstMatch
    expectation(for: NSPredicate(format: "value BEGINSWITH %@", "bookmarked"), evaluatedWith: bookmarked)
    waitForExpectations(timeout: 5)
    XCTAssertEqual(rows(app).element(boundBy: 0).label, "new hnote (1)", "bookmarked rows sort first")
    waitForOutbox(app, "bookmarks 1 · tombstones 0")

    // Delete through the ⋯ of the other card: confirm first, then gone.
    let victimMore = more.matching(NSPredicate(format: "label == %@", "more actions for new hnote (2)")).firstMatch
    victimMore.tap()
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    menu.buttons["delete"].tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 3), "delete asks for confirmation first")
    XCTAssertEqual(rows(app).count, 2, "nothing is deleted before confirming")
    sheet.buttons["delete"].tap()
    expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: rows(app))
    waitForExpectations(timeout: 5)
    XCTAssertEqual(rows(app).firstMatch.label, "new hnote (1)")
    XCTAssertEqual(more.count, 1)
    waitForOutbox(app, "bookmarks 1 · tombstones 1")
    XCTAssertFalse(app.buttons["back-button"].exists, "no notebook opened along the way")
  }

  /// A real finger is not perfectly still, and raven's rows also open their
  /// actions on a short swipe left (longPress.ts SWIPE): both must open the
  /// menu, and the notebook must stay closed.
  func testDriftingPressAndSwipeLeftOpenTheMenu() throws {
    continueAfterFailure = false
    let app = launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    createNotebook(app, expectCount: 1)
    let row = rows(app).firstMatch
    let menu = app.descendants(matching: .any).matching(identifier: "menu").firstMatch
    func closeMenu() {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
      expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: menu)
      waitForExpectations(timeout: 3)
    }

    // Lands, drifts 8 pt in the first quarter second (under the ~10 pt at
    // which the list starts scrolling instead — raven's SLOP), then holds.
    let centre = CGPoint(x: row.frame.midX, y: row.frame.midY)
    var finger = MultiTouch.Finger(start: centre, lift: 0)
    finger.move(to: CGPoint(x: centre.x + 3, y: centre.y + 8), over: 0.25)
    finger.hold(until: 0.9)
    MultiTouch.perform([finger], settle: 0.3)
    XCTAssertTrue(menu.waitForExistence(timeout: 3), "a drifting press still opens the menu")
    XCTAssertFalse(app.buttons["back-button"].exists)
    closeMenu()
    XCTAssertFalse(app.buttons["back-button"].exists, "closing the menu does not open the notebook")

    // Swipe left: the same menu.
    MultiTouch.drag(from: centre, to: CGPoint(x: centre.x - 90, y: centre.y + 2), duration: 0.3, settle: 0.3)
    XCTAssertTrue(menu.waitForExistence(timeout: 3), "a swipe left opens the menu")
    XCTAssertTrue(menu.buttons["bookmark"].exists)
    XCTAssertFalse(app.buttons["back-button"].exists)
    closeMenu()

    // A short tap still opens the notebook.
    row.tap()
    XCTAssertTrue(app.buttons["back-button"].waitForExistence(timeout: 10))
  }
}
