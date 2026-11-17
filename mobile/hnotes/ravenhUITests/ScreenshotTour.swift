import XCTest

/// Opt-in evidence tour: walks the app's screens (list, create sheet, notebook
/// with pages, page manager + select pages, tabs, settings, menus, the ⋯
/// card menu, the trash and its delete-forever confirmation sheet) and writes a PNG of each to
/// `RAVENH_SHOTS_DIR` (forward it as `TEST_RUNNER_RAVENH_SHOTS_DIR` through
/// xcodebuild; `RAVENH_SHOTS_TAG` names the device/appearance). Skipped in a
/// normal `npm run test:ravenh`. Same closed loopback server as SmokeTests, so
/// nothing leaves the machine.
final class ScreenshotTour: XCTestCase {
  private var dir: String!
  private var tag = ""

  override func setUpWithError() throws {
    let env = ProcessInfo.processInfo.environment
    guard let out = env["RAVENH_SHOTS_DIR"], !out.isEmpty else { throw XCTSkip("RAVENH_SHOTS_DIR not set") }
    dir = out
    tag = env["RAVENH_SHOTS_TAG"] ?? "sim"
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    continueAfterFailure = false
  }

  private func shoot(_ name: String) {
    // Let the last transition settle.
    Thread.sleep(forTimeInterval: 0.6)
    let png = XCUIScreen.main.screenshot().pngRepresentation
    let path = (dir as NSString).appendingPathComponent("\(name)-\(tag).png")
    XCTAssertNoThrow(try png.write(to: URL(fileURLWithPath: path)))
  }

  private func waitSaved(_ app: XCUIApplication) {
    let saved = app.descendants(matching: .any).matching(identifier: "save-state").firstMatch
    expectation(for: NSPredicate(format: "label == %@", "saved"), evaluatedWith: saved)
    waitForExpectations(timeout: 10)
  }

  private func newNotebook(_ app: XCUIApplication, infinite: Bool = false) {
    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.buttons["create-button"].waitForExistence(timeout: 5))
    if infinite { app.descendants(matching: .any).matching(identifier: "infinite-toggle").firstMatch.tap() }
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))
  }

  func testTour() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1"]
    app.launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    shoot("list-empty")

    app.buttons["new-notebook-button"].tap()
    XCTAssertTrue(app.buttons["create-button"].waitForExistence(timeout: 5))
    shoot("create-sheet")
    app.buttons["create-button"].tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))
    app.buttons["test-ink-button"].tap()
    waitSaved(app)

    app.buttons["add page"].tap()
    XCTAssertTrue(app.buttons["grid dark"].waitForExistence(timeout: 5))
    shoot("add-page-sheet")
    app.buttons["grid dark"].tap()
    app.buttons["add page"].tap()
    XCTAssertTrue(app.buttons["grid light"].waitForExistence(timeout: 5))
    app.buttons["grid light"].tap()
    Thread.sleep(forTimeInterval: 0.8)
    app.buttons["test-ink-button"].tap()
    waitSaved(app)

    // Rename inline.
    app.buttons["hnote-title"].tap()
    let field = app.textFields["notebook title"]
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    // The field opens with the current title (like raven's inline input); clear it first.
    let existing = (field.value as? String) ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count + 2))
    field.typeText("meeting notes\n")
    Thread.sleep(forTimeInterval: 0.5)
    shoot("notebook")

    app.buttons["pages-button"].tap()
    XCTAssertTrue(app.buttons["page 1"].waitForExistence(timeout: 5))
    shoot("page-manager")
    app.buttons["select"].tap()
    shoot("page-manager-select-none")
    app.buttons["page 1"].tap()
    shoot("page-manager-select")
    app.buttons["done"].tap()
    app.buttons["close"].tap()

    app.buttons["back-button"].tap()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 5))
    newNotebook(app)
    app.buttons["back-button"].tap()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 5))
    newNotebook(app, infinite: true)
    app.buttons["test-ink-button"].tap()
    waitSaved(app)
    shoot("notebook-infinite")
    // Three notebooks open as tabs; switch to the first one.
    app.buttons.matching(identifier: "notebook-tab").matching(NSPredicate(format: "label == %@", "meeting notes")).firstMatch.tap()
    Thread.sleep(forTimeInterval: 0.8)
    shoot("tabs")
    app.buttons["library-tab"].tap()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 5))
    shoot("tabs-library")

    // Row long-press → bookmark.
    // (A tab carries the same title; the row is the one with the row identifier.)
    let row = app.descendants(matching: .any).matching(identifier: "notebook-row").matching(NSPredicate(format: "label == %@", "meeting notes")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    row.press(forDuration: 0.8)
    XCTAssertTrue(app.buttons["bookmark"].waitForExistence(timeout: 3), app.debugDescription)
    shoot("list-row-actions")
    app.buttons["bookmark"].tap()
    Thread.sleep(forTimeInterval: 0.4)
    // The home grid: page-1 covers once decoded.
    let covered = app.descendants(matching: .any).matching(identifier: "notebook-row").matching(NSPredicate(format: "value CONTAINS %@", "cover"))
    expectation(for: NSPredicate(format: "count >= 1"), evaluatedWith: covered)
    waitForExpectations(timeout: 10)
    shoot("list")

    // The visible ⋯ on a card → the same row menu; "move to trash" → the
    // trash (header icon) with its cover, deletion date, restore and delete
    // forever; delete forever → the confirmation sheet over the light dim.
    app.buttons.matching(identifier: "notebook-row-more").element(boundBy: 1).tap()
    XCTAssertTrue(app.buttons["move to trash"].waitForExistence(timeout: 3))
    shoot("list-more-menu")
    app.buttons["move to trash"].tap()
    XCTAssertTrue(app.buttons["trash (1)"].waitForExistence(timeout: 3))
    app.buttons["trash-button"].tap()
    let trashed = app.descendants(matching: .any).matching(identifier: "trash-row").firstMatch
    XCTAssertTrue(trashed.waitForExistence(timeout: 3))
    shoot("trash")
    app.buttons["trash-delete-forever"].firstMatch.tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "sheet").firstMatch.waitForExistence(timeout: 3))
    shoot("delete-sheet")
    app.buttons["cancel"].tap()
    app.buttons["empty-trash-button"].tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "sheet").firstMatch.waitForExistence(timeout: 3))
    shoot("empty-trash-sheet")
    app.buttons["cancel"].tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "sheet").firstMatch
    expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: sheet)
    waitForExpectations(timeout: 3)
    app.buttons["trash-restore"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["nothing in trash."].waitForExistence(timeout: 3))
    shoot("trash-empty")
    app.buttons["back to files"].tap()
    XCTAssertTrue(app.buttons["trash (0)"].waitForExistence(timeout: 3))

    app.buttons["change sort order"].tap()
    XCTAssertTrue(app.buttons["file name (a to z)"].waitForExistence(timeout: 3))
    shoot("sort-menu")
    app.buttons["file name (a to z)"].tap()
    app.buttons["change sort order"].tap()
    app.buttons["modified time (new to old)"].tap()

    app.buttons["bookmarks"].tap()
    shoot("list-bookmarks")
    app.buttons["search handwritten notes"].firstMatch.tap()
    shoot("list-search")
    app.buttons["files"].tap()

    app.buttons["settings-button"].tap()
    XCTAssertTrue(app.buttons["sync-now-button"].waitForExistence(timeout: 5))
    app.buttons["sync-now-button"].tap()
    let status = app.descendants(matching: .any).matching(identifier: "sync-status").firstMatch
    expectation(for: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "failed", "failed"), evaluatedWith: status)
    waitForExpectations(timeout: 15)
    shoot("settings")

    // The api token rows with a token stored (Keychain; RAVENH_RESET clears it next launch).
    let tokenField = app.secureTextFields["api-token-field"]
    tokenField.tap()
    tokenField.typeText("tour-token")
    app.buttons["save-token-button"].tap()
    let stored = app.descendants(matching: .any).matching(identifier: "api-token-stored").firstMatch
    expectation(for: NSPredicate(format: "label CONTAINS %@", "a token is stored on this device"), evaluatedWith: stored)
    waitForExpectations(timeout: 5)
    // (iOS blanks secure fields in screenshots; the "stored" row and the note carry the state.)
    app.swipeUp()
    shoot("settings-token")
  }
}
