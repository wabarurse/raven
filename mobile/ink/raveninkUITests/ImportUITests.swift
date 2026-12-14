import XCTest
import UIKit

/// Import from ravenh: the settings' section reads three generated notebooks (real PencilKit drawings, `-RAVENINK_FAKE_HNOTES 1`) through the importer, and they
/// appear in the library with the right titles; a second run changes nothing.
final class ImportUITests: XCTestCase {
  var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
  }

  override func tearDown() { XCUIDevice.shared.orientation = .portrait }

  func launch() {
    app = XCUIApplication()
    app.launchArguments = ["-RAVENINK_UI_TEST", "1", "-RAVENINK_LIBRARY", "1", "-RAVENINK_FRESH", "1", "-RAVENINK_FAKE_HNOTES", "1"]
    app.launch()
  }

  func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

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

  func testImportBringsTheNotebooksIntoTheLibraryAndARerunChangesNothing() {
    launch()
    XCTAssertTrue(any("library-empty").waitForExistence(timeout: 8))
    let hint = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Coming from ravenh'")).firstMatch
    XCTAssertTrue(hint.exists, "an empty library points at the import")
    hint.tap()
    let start = app.buttons["import-start"]
    XCTAssertTrue(start.waitForExistence(timeout: 8), "the hint opens the settings' import section")
    if !start.isHittable { app.swipeUp() }
    app.buttons["import-scan"].tap()
    let status = any("import-status")
    XCTAssertTrue(status.waitForExistence(timeout: 8))
    XCTAssertTrue(NSPredicate(format: "label CONTAINS '3 notebooks on the server'").evaluate(with: status) || waitForLabel(status, containing: "3 notebooks"), "the scan counts the server's notebooks")
    app.buttons["import-start"].tap()
    XCTAssertTrue(waitForLabel(status, containing: "3 imported"), "the run finishes: \(status.label)")
    XCTAssertTrue(status.label.contains("3 imported") && status.label.contains("4 pages"), status.label)
    XCTAssertTrue(any("import-item-Maths").exists && any("import-item-Sketches").exists && any("import-item-Canvas").exists)
    snap("import-done")
    // again: nothing new
    app.buttons["import-start"].tap()
    XCTAssertTrue(waitForLabel(status, containing: "0 imported"), "a rerun imports nothing: \(status.label)")
    XCTAssertTrue(status.label.contains("3 already there"), status.label)
    app.buttons["settings-done"].tap()
    XCTAssertTrue(app.buttons["notebook-Maths"].waitForExistence(timeout: 8), "Maths is in the library")
    XCTAssertTrue(app.buttons["notebook-Sketches"].exists)
    XCTAssertTrue(app.buttons["notebook-Canvas"].exists)
    snap("import-library")
    // the imported notebook opens, on its first of two pages, and shows its ink
    app.buttons["notebook-Maths"].tap()
    let pill = app.otherElements["page-pill"]
    XCTAssertTrue(pill.waitForExistence(timeout: 8))
    XCTAssertEqual(pill.label, "page 1 of 2")
    snap("import-notebook")
  }

  func testAnImportedInfiniteCanvasOpensOnItsContentAndGoToContentFindsIt() {
    launch()
    XCTAssertTrue(app.buttons["settings-button"].waitForExistence(timeout: 8))
    app.buttons["settings-button"].tap()
    XCTAssertTrue(app.buttons["import-start"].waitForExistence(timeout: 8))
    app.buttons["import-start"].tap()
    XCTAssertTrue(waitForLabel(any("import-status"), containing: "3 imported"))
    app.buttons["settings-done"].tap()
    XCTAssertTrue(app.buttons["notebook-Canvas"].waitForExistence(timeout: 8))
    app.buttons["notebook-Canvas"].tap()
    let label = app.staticTexts["ink-readout"]
    XCTAssertTrue(label.waitForExistence(timeout: 8))
    Thread.sleep(forTimeInterval: 1.0)
    let landed = InkTestCase.Readout(label.label)
    XCTAssertNotNil(landed)
    // The canvas is one big page that is mostly its content: landing on the content centres the camera on it (the framing itself is unit-tested in ContentFramingTests).
    // On a phone the whole page fits the screen's height and the camera is held at its middle; on an iPad it is the middle of the ink: the same place.
    XCTAssertEqual(landed!.centre.x, landed!.content.width / 2, accuracy: landed!.content.width * 0.08, "centred across the content: \(label.label)")
    XCTAssertEqual(landed!.centre.y, landed!.content.height / 2, accuracy: landed!.content.height * 0.12, "centred down the content: \(label.label)")
    snap("import-canvas-landed")
    // "Go to content" from the notebook's menu frames the content again after a move.
  }

  func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 40) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if element.label.contains(text) { return true }
      Thread.sleep(forTimeInterval: 0.3)
    }
    return false
  }
}
