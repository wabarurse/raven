import XCTest

/// Launches the app with an empty store and no reachable server
/// (`RAVEN_TEST_API_URL` = a closed loopback port), the way a test run must:
/// nothing here can contact a real server.
enum TestApp {
  /// TCP port 9 (discard) on loopback: nothing listens, connections are refused at once.
  static let closedServer = "http://127.0.0.1:9"

  static func launch(reset: Bool = true, server: String = closedServer, extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVEN_UI_TEST", "1", "-RAVEN_TEST_API_URL", server] + (reset ? ["-RAVEN_RESET", "1"] : []) + extra
    app.launch()
    return app
  }
}

extension XCUIElement {
  @discardableResult
  func waitToExist(_ timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    XCTAssertTrue(waitForExistence(timeout: timeout), "\(self) did not appear", file: file, line: line)
    return self
  }

  func waitToVanish(_ timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) {
    let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: self)
    XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout), .completed, "\(self) did not go away", file: file, line: line)
  }
}

final class SmokeTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// The list: create, open, back, bookmark and trash from the row menu,
  /// restore from the trash. All local; the server is unreachable throughout.
  func testNotesListCreateBookmarkTrashRestore() {
    let app = TestApp.launch()
    XCTAssertEqual(app.staticTexts["pane-title"].waitToExist().label, "notes")
    XCTAssertTrue(app.staticTexts["empty-list"].waitToExist().label.contains("no notes yet"))

    // + new creates "new note (1)" and opens it.
    app.buttons["new-note-button"].tap()
    XCTAssertEqual(app.textFields["note-title"].waitToExist().value as? String, "new note (1)")
    app.buttons["back-button"].tap()
    let row = app.buttons.matching(identifier: "note-row").element(boundBy: 0)
    XCTAssertEqual(row.waitToExist().label, "new note (1)")
    XCTAssertFalse((row.value as? String ?? "").contains("bookmarked"))

    // Long-press opens the row menu; bookmark.
    row.press(forDuration: 0.8)
    app.buttons["bookmark"].waitToExist().tap()
    XCTAssertTrue((row.value as? String ?? "").contains("bookmarked"))
    app.buttons["bookmarks"].tap()
    XCTAssertEqual(app.staticTexts["pane-title"].label, "bookmarks")
    XCTAssertTrue(row.waitToExist().exists)
    app.buttons["files"].tap()

    // Long-press again; move to trash. The list empties, the trash counts one.
    row.press(forDuration: 0.8)
    app.buttons["move to trash"].waitToExist().tap()
    XCTAssertTrue(app.staticTexts["empty-list"].waitToExist().exists)
    XCTAssertEqual(app.buttons["trash-button"].label, "trash (1)")

    // The trash lists it; restore brings it back.
    app.buttons["trash-button"].tap()
    XCTAssertEqual(app.staticTexts["pane-title"].label, "trash")
    XCTAssertEqual(app.staticTexts["trash-row"].waitToExist().label, "new note (1)")
    app.buttons["restore new note (1)"].tap()
    XCTAssertTrue(app.staticTexts["empty-list"].waitToExist().label.contains("nothing in trash"))
    app.buttons["back to files"].tap()
    XCTAssertEqual(row.waitToExist().label, "new note (1)")

    // The failed sync says so in the footer, without blocking any of the above.
    XCTAssertEqual(app.buttons["sync-pill"].value as? String, "saved locally · retry sync")
  }

  /// Settings: the server is pinned for the run and shown read-only; the api
  /// token is saved to the Keychain and can be cleared.
  func testSettingsStoresAndClearsTheApiToken() {
    let app = TestApp.launch()
    app.buttons["settings-button"].waitToExist().tap()
    XCTAssertEqual(app.staticTexts["server-url"].waitToExist().label, TestApp.closedServer)
    XCTAssertTrue(app.staticTexts["api-token-stored"].label.hasPrefix("no token stored on this phone"))
    XCTAssertFalse(app.buttons["clear-token-button"].isEnabled)

    let field = app.secureTextFields["api-token-field"]
    field.tap()
    field.typeText("test-token-123")
    app.buttons["save-token-button"].tap()
    XCTAssertTrue(app.staticTexts["api-token-stored"].label.hasPrefix("a token is stored on this phone"))
    XCTAssertEqual(app.staticTexts["settings-note"].waitToExist().label, "api token saved. syncing now.")

    app.buttons["clear-token-button"].tap()
    XCTAssertTrue(app.staticTexts["api-token-stored"].label.hasPrefix("no token stored on this phone"))
    app.buttons["done"].tap()
    app.otherElements["sheet"].waitToVanish()
  }
}
