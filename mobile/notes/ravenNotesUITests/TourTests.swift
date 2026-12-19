import XCTest

/// Walks the editor-first screens with the demo notes and, with `RAVEN_SHOTS_DIR`, saves a picture of each: the
/// library, the editor, the editor with the pill, the palette and settings. It asserts only that each screen shows.
final class TourTests: XCTestCase {
  func testTheScreensOfTheEditorFirstShell() throws {
    continueAfterFailure = false
    try FakeApi.reset()
    try FakeApi.seedDemo()
    let app = TestApp.launch(server: try FakeApi.require())
    let editor = app.textViews["note-editor"].waitToExist(15)
    Thread.sleep(forTimeInterval: 1)
    Shots.save("tour-editor")

    app.openLibrary()
    Thread.sleep(forTimeInterval: 0.6)
    Shots.save("tour-library")
    app.closeLibrary()

    editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
    app.buttons["format-bold"].waitToExist()
    Thread.sleep(forTimeInterval: 0.6)
    Shots.save("tour-editor-pill")
    app.buttons["format-dismiss-keyboard"].tap()

    app.buttons["palette-button"].tap()
    app.textFields["palette-field"].waitToExist()
    Thread.sleep(forTimeInterval: 0.6)
    Shots.save("tour-palette")
    app.textFields["palette-field"].typeText("atlas")
    Thread.sleep(forTimeInterval: 0.6)
    Shots.save("tour-palette-search")
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
    app.textFields["palette-field"].waitToVanish()

    app.openLibrary()
    app.buttons["settings-button"].tap()
    app.staticTexts["server-url"].waitToExist()
    Thread.sleep(forTimeInterval: 0.6)
    Shots.save("tour-settings")
  }
}
