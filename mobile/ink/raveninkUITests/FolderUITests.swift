import XCTest
import UIKit

/// Folders in the library: the tree opens one level at a time, the breadcrumb and the back button go up, a folder is made, renamed, moved and deleted (asking first when
/// it is not empty), a notebook is moved through the picker, and a search looks in every folder. The library starts from generated content
/// (`-RAVENINK_SEED_FOLDERS`: math117 / Problem Sets, Lectures, Syllabus; Reading; Ideas (empty); three notebooks at the top).
final class FolderUITests: XCTestCase {
  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
  }

  override func tearDown() { XCUIDevice.shared.orientation = .portrait }

  func launch() {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1", "-RAVENINK_SEED_FOLDERS", "1"]
    app.launch()
    exists(folder("math117"), "the seeded library")
  }

  func snap(_ name: String) {
    let shot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let directory = URL(fileURLWithPath: "/tmp/ravenink-shots")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? shot.pngRepresentation.write(to: directory.appendingPathComponent(name + (UIDevice.current.userInterfaceIdiom == .pad ? "-ipad" : "-phone") + ".png"))
  }

  func exists(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(element.waitForExistence(timeout: timeout), what, file: file, line: line)
  }

  func gone(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
    let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
    XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: timeout), .completed, what, file: file, line: line)
  }

  func folder(_ name: String) -> XCUIElement { app.buttons["folder-\(name)"] }
  func notebook(_ title: String) -> XCUIElement { app.buttons["notebook-\(title)"] }

  func replaceText(_ field: XCUIElement, with text: String) {
    field.tap()
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + text)
  }

  func makeFolder(_ name: String) {
    app.buttons["new-folder-button"].tap()
    let field = app.alerts.textFields.firstMatch
    exists(field, "the new folder alert")
    replaceText(field, with: name)
    app.alerts.buttons["Create"].tap()
  }

  func testTheTreeOpensOneLevelAtATimeAndTheBreadcrumbGoesBackUp() {
    launch()
    snap("library-folders")
    XCTAssertTrue(notebook("Scratch").exists && folder("Reading").exists && folder("Ideas").exists, "the top level")
    XCTAssertFalse(notebook("Problem Set 1").exists, "a notebook inside a folder is not at the top")
    XCTAssertFalse(app.buttons["folder-back"].exists, "no way up from the top")

    folder("math117").tap()
    exists(app.buttons["crumb-math117"], "the breadcrumb names the folder")
    exists(folder("Problem Sets"), "its subfolder")
    exists(notebook("Syllabus"), "its notebook")
    XCTAssertFalse(notebook("Scratch").exists)
    snap("folder-open")

    folder("Problem Sets").tap()
    exists(notebook("Problem Set 4"), "the notebooks of the subfolder")
    exists(app.buttons["crumb-Problem Sets"], "two levels in the breadcrumb")
    snap("folder-nested")

    app.buttons["folder-back"].tap()
    exists(notebook("Syllabus"), "back one level")
    folder("Lectures").tap()
    exists(notebook("Lecture 2"), "a sibling folder")
    app.buttons["crumb-Library"].tap()
    exists(notebook("Scratch"), "the Library crumb goes to the top")
    folder("Ideas").tap()
    exists(any("library-empty"), "an empty folder says so")
    XCTAssertTrue(app.staticTexts["This folder is empty"].exists)
  }

  func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

  func testANewFolderIsMadeRenamedAndDeleted() {
    launch()
    makeFolder("Biology")
    exists(folder("Biology"), "the folder is made")
    makeFolder("biology")
    exists(app.alerts["Can't do that"], "a name that is taken is refused")
    app.alerts.buttons["OK"].tap()

    folder("Biology").press(forDuration: 1.0)
    app.buttons["Rename"].tap()
    let field = app.alerts.textFields.firstMatch
    exists(field, "the rename alert")
    replaceText(field, with: "Chemistry")
    app.alerts.buttons["Rename"].tap()
    exists(folder("Chemistry"), "renamed")
    gone(folder("Biology"), "the old name is gone")

    folder("Chemistry").press(forDuration: 1.0)
    app.buttons["Delete"].tap()
    gone(folder("Chemistry"), "an empty folder is deleted without a question")
    XCTAssertFalse(any("delete-folder-keep").exists)
  }

  func testANewNotebookIsMadeInTheFolderThatIsOpen() {
    launch()
    folder("Reading").tap()
    app.buttons["new-notebook-button"].tap()
    exists(app.otherElements["page-pill"], "the notebook opens")
    app.buttons["back-button"].tap()
    exists(app.buttons["crumb-Reading"], "still in the folder")
    exists(notebook("Untitled"), "the new notebook is in it")
    app.buttons["crumb-Library"].tap()
    gone(notebook("Untitled"), "and not at the top")
  }

  func testANotebookMovesToAFolderThroughThePicker() {
    launch()
    notebook("Scratch").press(forDuration: 1.0)
    exists(app.buttons["Move to folder"], "the hold menu offers it")
    app.buttons["Move to folder"].tap()
    exists(any("folder-picker"), "the folder picker")
    exists(any("folder-picker-Problem Sets"), "nested folders are listed")
    snap("folder-picker")
    any("folder-picker-Problem Sets").tap()
    gone(notebook("Scratch"), "it left the top")
    folder("math117").tap()
    folder("Problem Sets").tap()
    exists(notebook("Scratch"), "and is in the folder it was moved to")

    notebook("Scratch").press(forDuration: 1.0)
    app.buttons["Move to folder"].tap()
    any("folder-picker-top").tap()
    gone(notebook("Scratch"), "moved back to the top")
    app.buttons["crumb-Library"].tap()
    exists(notebook("Scratch"), "it is at the top again")
  }

  func testAFolderMovesIntoAnotherAndNotIntoItself() {
    launch()
    folder("Ideas").press(forDuration: 1.0)
    app.buttons["Move to folder"].tap()
    any("folder-picker-Reading").tap()
    gone(folder("Ideas"), "it left the top")
    folder("Reading").tap()
    exists(folder("Ideas"), "it is inside Reading")
    app.buttons["crumb-Library"].tap()

    folder("math117").press(forDuration: 1.0)
    app.buttons["Move to folder"].tap()
    let inside = any("folder-picker-Problem Sets")
    exists(inside, "its own subfolder is listed")
    XCTAssertFalse(inside.isEnabled, "but can't be chosen")
    app.buttons["Cancel"].firstMatch.tap()
    exists(folder("math117"), "nothing moved")
  }

  func testDeletingAFolderWithThingsInItAsksAndKeepsOrDeletesThem() {
    launch()
    folder("Reading").press(forDuration: 1.0)
    app.buttons["Delete"].tap()
    exists(any("delete-folder-keep"), "a folder with notebooks asks first")
    snap("folder-delete-asks")
    any("delete-folder-keep").tap()
    gone(folder("Reading"), "the folder is gone")
    exists(notebook("Paper A"), "its notebooks moved up to the top")
    exists(notebook("Paper B"), "all of them")

    folder("math117").press(forDuration: 1.0)
    app.buttons["Delete"].tap()
    any("delete-folder-contents").tap()
    gone(folder("math117"), "the folder is gone")
    XCTAssertFalse(notebook("Syllabus").exists || notebook("Problem Set 1").exists, "and what was inside it, at any depth, is deleted")
    exists(notebook("Paper A"), "the rest is untouched")
  }

  func testASearchLooksInEveryFolderAndSaysWhereTheNotebookIs() {
    launch()
    let search = app.textFields["library-search"]
    search.tap()
    search.typeText("problem set 3")
    exists(notebook("Problem Set 3"), "found in a folder two levels down")
    exists(any("place-Problem Set 3"), "with its place")
    XCTAssertEqual(any("place-Problem Set 3").label, "math117 / Problem Sets")
    snap("folder-search")
    any("library-search-clear").tap()
    search.typeText("lect")
    exists(folder("Lectures"), "folders are found by name too")
    folder("Lectures").tap()
    exists(notebook("Lecture 1"), "opening a found folder goes into it")
  }
}
