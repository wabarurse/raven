import XCTest
import UIKit

/// The app around the engine: the library, the tabs, the notebook's rows, the page panel, the settings. Each test starts in the library of a
/// throwaway directory (`-RAVENINK_LIBRARY 1`); no server exists (a test run has none unless RAVEN_TEST_API_URL says so).
final class AppUITests: XCTestCase {
  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
  }

  override func tearDown() { XCUIDevice.shared.orientation = .portrait }

  func launch(fresh: Bool = true, extra: [String] = []) {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1"] + (fresh ? ["-RAVENINK_FRESH", "1"] : []) + extra
    app.launch()
  }

  func snap(_ name: String) {
    let shot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let directory = URL(fileURLWithPath: "/tmp/ravenink-shots")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? shot.pngRepresentation.write(to: directory.appendingPathComponent(name + ".png"))
  }

  func exists(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(element.waitForExistence(timeout: timeout), what, file: file, line: line)
  }

  /// An element by identifier, whatever kind SwiftUI made it.
  func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

  /// Replaces the text of the alert's field.
  func replaceText(_ field: XCUIElement, with text: String) {
    field.tap()
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + text)
  }

  func pill() -> String { app.otherElements["page-pill"].label }

  @discardableResult
  func newNotebook() -> XCUIElement {
    let plus = app.buttons["new-notebook-button"]
    exists(plus, "the library's + button")
    plus.tap()
    let pill = app.otherElements["page-pill"]
    exists(pill, "the notebook opens")
    return pill
  }

  // MARK: Library

  func testTheLibraryStartsEmptyAndANewNotebookOpensInATab() {
    launch()
    exists(any("library-empty"), "an empty library says so")
    snap("library-empty")
    newNotebook()
    XCTAssertEqual(pill(), "page 1 of 1")
    exists(any("tab-Untitled"), "the notebook has a tab")
    XCTAssertTrue(app.buttons["pen-button"].exists && app.buttons["eraser-button"].exists && app.buttons["lasso-button"].exists, "the tools the engine has")
    XCTAssertEqual(app.buttons["pen-button"].value as? String, "selected")
    XCTAssertFalse(app.buttons["undo-button"].isEnabled, "nothing to undo yet")
    snap("notebook")
    app.buttons["back-button"].tap()
    exists(app.buttons["notebook-Untitled"], "the notebook is in the library")
    snap("library-one")
  }

  func testRenameBookmarkAndDeleteFromTheLibrary() {
    launch()
    newNotebook()
    app.buttons["back-button"].tap()
    let card = app.buttons["notebook-Untitled"]
    exists(card, "the card")
    card.press(forDuration: 1.0)
    exists(app.buttons["Rename"], "the context menu")
    app.buttons["Rename"].tap()
    let field = app.alerts.textFields.firstMatch
    exists(field, "the rename alert")
    replaceText(field, with: "Maths")
    app.alerts.buttons["Rename"].tap()
    exists(app.buttons["notebook-Maths"], "renamed")

    app.buttons["notebook-Maths"].press(forDuration: 1.0)
    exists(app.buttons["Bookmark"], "the menu again")
    app.buttons["Bookmark"].tap()
    app.buttons["section-bookmarked"].tap()
    exists(app.buttons["notebook-Maths"], "bookmarked notebooks section")
    app.buttons["section-pdfs"].tap()
    XCTAssertTrue(any("library-empty").waitForExistence(timeout: 4), "no PDFs here")
    app.buttons["section-all"].tap()

    app.buttons["notebook-Maths"].press(forDuration: 1.0)
    exists(app.buttons["Delete"], "delete in the menu")
    app.buttons["Delete"].tap()
    exists(app.buttons["Delete notebook"], "it asks first")
    // On an iPad the question is a popover: a tap outside it is "cancel".
    if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() } else { app.otherElements["PopoverDismissRegion"].tap() }
    XCTAssertTrue(app.buttons["notebook-Maths"].exists, "cancel keeps it")
    app.buttons["notebook-Maths"].press(forDuration: 1.0)
    app.buttons["Delete"].tap()
    app.buttons["Delete notebook"].tap()
    exists(any("library-empty"), "deleted")
  }

  func testSearchFiltersTheWall() {
    launch()
    newNotebook(); app.buttons["back-button"].tap()
    newNotebook()
    // Two untitled notebooks: search for something else shows none.
    app.buttons["back-button"].tap()
    let search = app.textFields["library-search"]
    exists(search, "the search field")
    search.tap()
    search.typeText("zzz")
    exists(any("library-empty"), "no match")
  }

  func testTheNotebookSurvivesARelaunch() {
    launch()
    newNotebook()
    // The title in the navigation row renames; a phone has no room for it there and renames from "more".
    if app.buttons["title-button"].exists { app.buttons["title-button"].tap() } else { any("more-menu").tap(); app.buttons["Rename"].tap() }
    let field = app.alerts.textFields.firstMatch
    exists(field, "rename alert")
    replaceText(field, with: "Kept")
    app.alerts.buttons["Rename"].tap()
    exists(any("tab-Kept"), "the tab follows the title")
    app.terminate()
    launch(fresh: false)
    exists(app.buttons["notebook-Kept"], "the library still has it")
  }

  // MARK: Tabs

  func testOpeningNotebooksAddsTabsAndTheXClosesThem() {
    launch()
    newNotebook()
    app.buttons["back-button"].tap()
    newNotebook()
    XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-Untitled'")).count, 2, "two tabs")
    snap("two-tabs")
    // The x of a tab closes it; the notebook stays in the library.
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-close-'")).firstMatch.tap()
    XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-Untitled'")).count, 1, "one tab left")
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-close-'")).firstMatch.tap()
    exists(app.buttons["new-notebook-button"], "the last tab closed shows the library")
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebook-'")).count, 2, "both notebooks are still there")
  }

  // MARK: Pages

  func testAddDeleteAndReorderPagesWithUndo() {
    launch()
    newNotebook()
    app.buttons["add-page-button"].tap()
    app.buttons["add-page-button"].tap()
    XCTAssertTrue(app.otherElements["page-pill"].waitForExistence(timeout: 3))
    expect(pill: "page 3 of 3")
    app.buttons["pages-button"].tap()
    exists(any("page-panel"), "the page panel")
    exists(any("page-row-3"), "three rows")
    snap("page-panel")
    // Select page 2 and delete it (asks first); undo brings it back.
    app.buttons["page-select-2"].tap()
    snap("page-selected")
    XCTAssertTrue(app.buttons["panel-delete"].waitForExistence(timeout: 3), app.debugDescription)
    app.buttons["panel-delete"].tap()
    exists(app.buttons["Delete"], "it asks")
    app.buttons["Delete"].tap()
    expect(pill: "page 2 of 2")
    app.buttons["undo-button"].tap()
    expect(pillEnding: "of 3")
    // Reorder: drag page 3's row above page 1; undo restores.
    let third = any("page-row-3"), first = any("page-row-1")
    third.press(forDuration: 0.6, thenDragTo: first)
    Thread.sleep(forTimeInterval: 0.8)
    XCTAssertTrue(app.buttons["undo-button"].isEnabled)
    app.buttons["panel-close"].tap()
  }

  func expect(pillEnding text: String, timeout: TimeInterval = 6, file: StaticString = #filePath, line: UInt = #line) {
    let predicate = NSPredicate(format: "label ENDSWITH %@", text)
    let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.otherElements["page-pill"])], timeout: timeout)
    XCTAssertEqual(result, .completed, "the pill ends '\(text)', it reads '\(pill())'", file: file, line: line)
  }

  func expect(pill text: String, timeout: TimeInterval = 6, file: StaticString = #filePath, line: UInt = #line) {
    let predicate = NSPredicate(format: "label == %@", text)
    let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app.otherElements["page-pill"])], timeout: timeout)
    XCTAssertEqual(result, .completed, "the pill reads '\(text)', it reads '\(pill())'", file: file, line: line)
  }

  // MARK: Tool row

  func testTheToolRowFollowsTheTool() {
    launch()
    newNotebook()
    XCTAssertTrue(app.buttons["toolbar-swatch-F3F3F3"].exists, "the pen shows its ink colours")
    XCTAssertTrue(app.buttons["pen-width-1"].exists, "and three widths")
    app.buttons["eraser-button"].tap()
    XCTAssertEqual(app.buttons["eraser-button"].value as? String, "selected")
    XCTAssertFalse(app.buttons["toolbar-swatch-F3F3F3"].exists, "the eraser has sizes, not colours")
    XCTAssertTrue(app.buttons["eraser-width-0"].exists)
    app.buttons["lasso-button"].tap()
    XCTAssertFalse(app.buttons["eraser-width-0"].exists || app.buttons["pen-width-0"].exists, "the lasso has none")
    app.buttons["pen-button"].tap()
    app.revealInToolRow(app.buttons["toolbar-swatch-FF6B5E"]).tap()
    XCTAssertEqual(app.buttons["toolbar-swatch-FF6B5E"].value as? String, "selected")
    snap("tool-row")
    app.revealInToolRow(app.buttons["pen-button"]).tap()   // second tap: the popover
    exists(app.sliders["pen-thickness"], "the pen's settings")
    snap("pen-popover")
  }

  // MARK: Settings

  func testSettingsKeepTheAddressAndTheTokenAndSyncIsOffInATestRun() {
    launch()
    app.buttons["settings-button"].tap()
    let url = app.textFields["settings-url"]
    exists(url, "the server address")
    XCTAssertEqual(url.value as? String, "https://twozero-api.wq0x2e82a.com")
    XCTAssertFalse(app.buttons["settings-sync-now"].isEnabled, "a test run has no server: sync now is off")
    exists(app.secureTextFields["settings-token"], "the token field")
    snap("settings")
    app.buttons["settings-done"].tap()
    XCTAssertTrue(app.staticTexts["sync is off: test run"].exists || app.buttons["sync-status"].exists)
  }
}
