import XCTest

/// The pen popover (colour wheel, width slider) and its presets: the four
/// shipped swatches, save the pen in hand, see it in the toolbar, relaunch and
/// still have it, remove it.
final class PenPresetsTests: XCTestCase {
  private func launch(reset: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-RAVENH_UI_TEST", "1", "-RAVEN_TEST_API_URL", "http://127.0.0.1:1"] + (reset ? ["-RAVENH_RESET", "1"] : [])
    app.launch()
    return app
  }

  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The toolbar's preset swatches (the popover lists them too, as "preset-option").
  private func swatch(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(identifier: "preset-swatch").matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  private func savedPresets(_ app: XCUIApplication) -> XCUIElementQuery {
    app.buttons.matching(identifier: "preset-swatch").matching(NSPredicate(format: "label ENDSWITH 'pt'"))
  }

  private func dismissPopover(_ app: XCUIApplication) {
    let region = app.otherElements["PopoverDismissRegion"]
    if region.exists { region.tap() } else { app.otherElements["hnote-canvas"].firstMatch.tap() }
  }

  func testColourWheelWidthSliderAndPresetsPersist() throws {
    continueAfterFailure = false
    var app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))

    // The shipped presets, white first and selected.
    for name in ["white", "orange", "blue", "pink"] {
      XCTAssertTrue(swatch(app, name).exists, "default preset \(name)")
    }
    XCTAssertTrue(swatch(app, "white").isSelected)
    swatch(app, "blue").revealInToolbarAndTap(app)
    XCTAssertTrue(swatch(app, "blue").isSelected)

    // Pen popover: the wheel picks a new colour, the slider a new width.
    app.buttons["pen-settings"].revealInToolbarAndTap(app)
    let wheel = app.descendants(matching: .any)["pen-color-wheel"]
    XCTAssertTrue(wheel.waitForExistence(timeout: 5))
    let hexBefore = app.staticTexts["pen-color-hex"].label
    // Three o'clock at the rim: pure hue 0 (red) at full saturation.
    wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
    let hex = app.staticTexts["pen-color-hex"]
    expectation(for: NSPredicate(format: "label != %@", hexBefore), evaluatedWith: hex)
    waitForExpectations(timeout: 3)
    let picked = hex.label
    XCTAssertTrue(picked.hasPrefix("#F") || picked.hasPrefix("#E"), "red-ish from the rim at 3 o'clock: \(picked)")
    app.sliders["pen-width"].adjust(toNormalizedSliderPosition: 0.6)
    XCTAssertFalse(swatch(app, "blue").isSelected, "the pen no longer matches a preset")
    shot(app, "pen-popover")
    app.buttons["save-preset"].tap()
    expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: savedPresets(app))
    waitForExpectations(timeout: 3)
    dismissPopover(app)

    let saved = savedPresets(app).firstMatch
    XCTAssertTrue(saved.waitForExistence(timeout: 3))
    XCTAssertTrue(saved.isSelected, "the new preset is the pen in hand")
    let label = saved.label
    shot(app, "toolbar-with-preset")

    // Relaunch: the preset is still in the toolbar.
    app.terminate()
    app = launch(reset: false)
    // The notebook's tab reopens with the app (or open it from the list).
    let ink = app.buttons["test-ink-button"]
    if !ink.waitForExistence(timeout: 10) {
      let row = app.descendants(matching: .any).matching(identifier: "notebook-row").firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      row.tap()
      XCTAssertTrue(ink.waitForExistence(timeout: 10))
    }
    XCTAssertTrue(swatch(app, label).waitForExistence(timeout: 5), "preset \(label) survives a relaunch")
    XCTAssertTrue(swatch(app, "white").exists)

    // Remove it from the popover.
    app.buttons["pen-settings"].revealInToolbarAndTap(app)
    let remove = app.buttons["remove preset \(label)"]
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    dismissPopover(app)
    expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: swatch(app, label))
    waitForExpectations(timeout: 3)
    XCTAssertEqual(savedPresets(app).count, 0)
  }
}
