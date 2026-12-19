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

extension XCUIApplication {
  /// The library slides in from the left (the grid button).
  func openLibrary() {
    buttons["library-button"].waitToExist().tap()
    staticTexts["pane-title"].waitToExist()
  }

  /// A tap on the dim, where the editor shows past the drawer.
  func closeLibrary() {
    windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
    staticTexts["pane-title"].waitToVanish()
  }

  /// A row of the library by its note's title.
  func libraryRow(_ title: String) -> XCUIElement {
    buttons.matching(identifier: "note-row").matching(NSPredicate(format: "label == %@", title)).firstMatch
  }

  /// Open the palette from the header and type into it.
  func search(_ text: String) {
    buttons["palette-button"].waitToExist().tap()
    let field = textFields["palette-field"].waitToExist()
    field.typeText(text)
  }
}

final class SmokeTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// With nothing stored the editor offers the first note; then the library: create, pin and trash from the row
  /// menu, restore from the trash. All local; the server is unreachable throughout.
  func testLibraryCreatePinTrashRestore() {
    let app = TestApp.launch()
    XCTAssertTrue(app.buttons["empty-new-note"].waitToExist().exists)

    // + new creates "new note (1)" and opens it.
    app.buttons["new-note-button"].tap()
    XCTAssertEqual(app.textFields["note-title"].waitToExist().value as? String, "new note (1)")
    app.openLibrary()
    XCTAssertEqual(app.staticTexts["pane-title"].label, "Notes")
    let row = app.libraryRow("new note (1)")
    XCTAssertTrue(row.waitToExist().exists)
    XCTAssertFalse((row.value as? String ?? "").contains("pinned"))

    // Long-press opens the row menu; pin.
    row.press(forDuration: 0.8)
    app.buttons["row-pin"].waitToExist().tap()
    let pinned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "pinned"), object: row)
    XCTAssertEqual(XCTWaiter().wait(for: [pinned], timeout: 5), .completed, "the row says it is pinned")

    // Long-press again; move to trash. The note goes, the trash counts one, a toast offers undo.
    row.press(forDuration: 0.8)
    app.buttons["row-trash"].waitToExist().tap()
    XCTAssertTrue(app.staticTexts["empty-list"].waitToExist().exists)
    XCTAssertEqual(app.buttons["trash-button"].label, "trash (1)")
    XCTAssertTrue(app.buttons["toast-action"].waitToExist().exists)

    // The trash lists it; restore brings it back.
    app.buttons["trash-button"].tap()
    XCTAssertEqual(app.staticTexts["pane-title"].label, "Trash")
    XCTAssertEqual(app.staticTexts["trash-row"].waitToExist().label, "new note (1)")
    app.buttons["restore new note (1)"].tap()
    XCTAssertTrue(app.staticTexts["empty-list"].waitToExist().label.contains("Nothing in trash"))
    app.buttons["files-pill"].tap()
    XCTAssertEqual(row.waitToExist().label, "new note (1)")

    // The failed sync says so in the footer, without blocking any of the above.
    XCTAssertEqual(app.buttons["library-sync-pill"].value as? String, "saved locally · retry sync")
  }

  /// Settings: the server is pinned for the run and shown read-only; the api
  /// token is saved to the Keychain and can be cleared.
  func testSettingsStoresAndClearsTheApiToken() {
    let app = TestApp.launch()
    app.openLibrary()
    app.buttons["settings-button"].waitToExist().tap()
    XCTAssertEqual(app.staticTexts["server-url"].waitToExist().label, TestApp.closedServer)
    XCTAssertTrue(app.staticTexts["api-token-stored"].label.hasPrefix("No token stored on this device"))
    XCTAssertFalse(app.buttons["clear-token-button"].isEnabled)

    let field = app.secureTextFields["api-token-field"]
    field.tap()
    field.typeText("test-token-123")
    app.buttons["save-token-button"].tap()
    XCTAssertTrue(app.staticTexts["api-token-stored"].label.hasPrefix("A token is stored on this device"))
    XCTAssertEqual(app.staticTexts["settings-note"].waitToExist().label, "api token saved. syncing now.")

    app.buttons["clear-token-button"].tap()
    XCTAssertTrue(app.staticTexts["api-token-stored"].label.hasPrefix("No token stored on this device"))
    app.buttons["done-button"].tap()
    app.otherElements["sheet"].waitToVanish()
  }

  /// The palette makes a note of what was typed, and the toast's undo brings a trashed note back.
  func testThePaletteCreatesNotesAndTrashHasUndo() {
    let app = TestApp.launch()
    app.buttons["new-note-button"].waitToExist().tap()
    app.textFields["note-title"].waitToExist()
    app.search("Meeting")
    app.buttons["palette-create"].waitToExist().tap()
    XCTAssertEqual(app.textFields["note-title"].waitToExist().value as? String, "Meeting")

    app.search("trash")
    app.buttons["palette-command-trash-note"].waitToExist().tap()
    XCTAssertEqual(app.textFields["note-title"].waitToExist().value as? String, "new note (1)", "the note before takes over")
    app.buttons["toast-action"].waitToExist().tap()
    XCTAssertEqual(app.textFields["note-title"].waitToExist().value as? String, "Meeting", "undo restores and reopens the note")
  }
}
