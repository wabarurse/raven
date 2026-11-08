import XCTest

/// The image tool: the three most recent photos are there the moment it
/// opens, a tap places one on the page; denied access leaves the gallery
/// button only. The photo library is the app's generated stand-in
/// (`-RAVENH_FAKE_PHOTOS`), so no permission alert and no real photos.
final class ImageInsertTests: XCTestCase {
  private func openNotebook(photos: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1", "-RAVENH_RESET", "1", "-RAVENH_FAKE_PHOTOS", photos]
    app.launch()
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))
    return app
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testRecentPhotosShowAtOnceAndATapInsertsOne() throws {
    continueAfterFailure = false
    let app = openNotebook(photos: "1")
    XCTAssertFalse(app.buttons["undo"].isEnabled)
    app.buttons["add-image-button"].revealInToolbarAndTap(app)
    let recents = app.buttons.matching(identifier: "recent-photo")
    // Prefetched as the notebook opened: present on the popover's first frame.
    XCTAssertTrue(recents.firstMatch.waitForExistence(timeout: 1))
    XCTAssertEqual(recents.count, 3)
    XCTAssertTrue(app.buttons["photo-gallery-button"].exists)
    XCTAssertFalse(app.buttons["photos-manage-limited"].exists)
    shot(app, "image-insert-recents")
    recents.element(boundBy: 0).tap()
    XCTAssertFalse(recents.firstMatch.waitForExistence(timeout: 1), "the popover closes")
    // The image landed on the page: an undoable edit.
    expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: app.buttons["undo"])
    waitForExpectations(timeout: 5)
    shot(app, "image-inserted")
  }

  func testLimitedAccessShowsTheSelectionAndChoosePhotos() throws {
    continueAfterFailure = false
    let app = openNotebook(photos: "limited")
    app.buttons["add-image-button"].revealInToolbarAndTap(app)
    XCTAssertTrue(app.buttons["photos-manage-limited"].waitForExistence(timeout: 2))
    XCTAssertEqual(app.buttons.matching(identifier: "recent-photo").count, 1)
    XCTAssertTrue(app.buttons["photo-gallery-button"].exists)
  }

  func testDeniedAccessLeavesTheGalleryButtonOnly() throws {
    continueAfterFailure = false
    let app = openNotebook(photos: "denied")
    app.buttons["add-image-button"].revealInToolbarAndTap(app)
    XCTAssertTrue(app.descendants(matching: .any)["photos-denied"].waitForExistence(timeout: 2))
    XCTAssertEqual(app.buttons.matching(identifier: "recent-photo").count, 0)
    let gallery = app.buttons["photo-gallery-button"]
    XCTAssertTrue(gallery.exists)
    shot(app, "image-insert-denied")
    gallery.tap()
    // The popover makes way for the system gallery (PHPicker, out of process).
    expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: gallery)
    waitForExpectations(timeout: 3)
  }
}
