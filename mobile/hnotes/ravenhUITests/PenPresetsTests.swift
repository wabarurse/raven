import XCTest

/// GoodNotes-style pen presets: the colour swatches and the width presets are
/// separate toolbar rows — picking one leaves the other alone — and (round 4)
/// separate popovers: the colour popover (swatches + wheel) and the width
/// popover (only the three widths + slider), neither scrolling. Add
/// a colour and recolour it with the wheel, resize a width with the slider,
/// relaunch and still have both, remove the colour; the highlighter's widths.
final class PenPresetsTests: XCTestCase {
  override func setUp() {
    super.setUp()
    XCUIDevice.shared.orientation = .portrait
  }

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

  /// The toolbar's colour swatches / width presets (the popover lists them as "color-option" / "width-option").
  private func color(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(identifier: "color-swatch").matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  private func width(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(identifier: "width-preset").matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  private func labels(_ query: XCUIElementQuery) -> [String] { query.allElementsBoundByIndex.map(\.label) }

  private func selectedLabel(_ app: XCUIApplication, _ identifier: String) -> String? {
    app.buttons.matching(identifier: identifier).allElementsBoundByIndex.first { $0.isSelected }?.label
  }

  private func dismissPopover(_ app: XCUIApplication) {
    let region = app.otherElements["PopoverDismissRegion"]
    if region.exists { region.tap() } else { app.otherElements["hnote-canvas"].firstMatch.tap() }
  }

  func testColoursAndWidthsAreSeparateAndPersist() throws {
    continueAfterFailure = false
    var app = launch(reset: true)
    XCTAssertTrue(app.staticTexts["pane-title"].waitForExistence(timeout: 10))
    app.buttons["new-notebook-button"].tap()
    let create = app.buttons["create-button"]
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    create.tap()
    XCTAssertTrue(app.buttons["test-ink-button"].waitForExistence(timeout: 10))

    // Two rows: the shipped colours (white in hand) and three widths (medium in hand).
    let colors = app.buttons.matching(identifier: "color-swatch")
    let widths = app.buttons.matching(identifier: "width-preset")
    XCTAssertEqual(labels(colors), ["white", "orange", "blue", "pink"])
    XCTAssertEqual(labels(widths), ["2 pt", "5 pt", "10 pt"])
    XCTAssertEqual(selectedLabel(app, "color-swatch"), "white")
    XCTAssertEqual(selectedLabel(app, "width-preset"), "5 pt")

    // Independent: a colour leaves the width alone and vice versa.
    color(app, "blue").revealInToolbarAndTap(app)
    XCTAssertEqual(selectedLabel(app, "color-swatch"), "blue")
    XCTAssertEqual(selectedLabel(app, "width-preset"), "5 pt")
    width(app, "10 pt").revealInToolbarAndTap(app)
    XCTAssertEqual(selectedLabel(app, "color-swatch"), "blue")
    XCTAssertEqual(selectedLabel(app, "width-preset"), "10 pt")
    shot(app, "toolbar-rows")

    // Two toolbar controls, two popovers: the colour popover holds the
    // swatches + wheel and nothing width-related.
    app.buttons["color-settings"].revealInToolbarAndTap(app)
    let add = app.buttons["add-color"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    XCTAssertFalse(app.sliders["pen-width"].exists, "no width slider in the colour popover")
    XCTAssertEqual(app.buttons.matching(identifier: "width-option").count, 0, "no widths in the colour popover")
    XCTAssertFalse(app.segmentedControls["pen-nib"].exists)
    add.tap()
    let options = app.buttons.matching(identifier: "color-option")
    expectation(for: NSPredicate(format: "count == 5"), evaluatedWith: options)
    waitForExpectations(timeout: 3)
    let wheel = app.descendants(matching: .any)["pen-color-wheel"]
    let hexBefore = app.staticTexts["pen-color-hex"].label
    // Three o'clock at the rim: pure hue 0 (red) at full saturation.
    wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
    let hex = app.staticTexts["pen-color-hex"]
    expectation(for: NSPredicate(format: "label != %@", hexBefore), evaluatedWith: hex)
    waitForExpectations(timeout: 3)
    let picked = hex.label
    XCTAssertTrue(picked.hasPrefix("#F") || picked.hasPrefix("#E"), "red-ish from the rim at 3 o'clock: \(picked)")
    // Fits without scrolling: the last control is fully inside the popover.
    let popover = app.popovers.firstMatch
    XCTAssertLessThanOrEqual(hex.frame.maxY, popover.frame.maxY, "colour popover fits: \(popover.frame) hex \(hex.frame)")
    XCTAssertEqual(popover.scrollViews.count, 0, "the colour popover does not scroll")
    shot(app, "color-popover")
    dismissPopover(app)

    // The width popover: only widths — the three presets and the slider,
    // whole on screen at once (no scrolling; round 3's slider was half cut off).
    app.buttons["width-settings"].revealInToolbarAndTap(app)
    let slider = app.sliders["pen-width"]
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    let widthPopover = app.popovers.firstMatch
    XCTAssertEqual(app.buttons.matching(identifier: "width-option").count, 3)
    XCTAssertEqual(app.buttons.matching(identifier: "color-option").count, 0, "no colours in the width popover")
    XCTAssertFalse(app.descendants(matching: .any)["pen-color-wheel"].exists, "no wheel in the width popover")
    XCTAssertFalse(app.buttons["add-color"].exists)
    XCTAssertEqual(widthPopover.scrollViews.count, 0, "the width popover does not scroll")
    XCTAssertTrue(widthPopover.frame.contains(slider.frame), "slider fully inside: popover \(widthPopover.frame) slider \(slider.frame)")
    XCTAssertTrue(app.frame.contains(widthPopover.frame), "popover on screen: \(widthPopover.frame)")
    slider.adjust(toNormalizedSliderPosition: 0.65)
    // The selected (third) width follows the slider.
    let thirdWidth = app.buttons.matching(identifier: "width-option").element(boundBy: 2)
    expectation(for: NSPredicate(format: "label != '10 pt' AND label ENDSWITH ' pt'"), evaluatedWith: thirdWidth)
    waitForExpectations(timeout: 3)
    let resized = thirdWidth.label
    XCTAssertTrue(thirdWidth.isSelected, "the resized width is the one in hand: \(app.debugDescription)")
    shot(app, "width-popover")
    dismissPopover(app)

    let newColour = picked.lowercased()
    XCTAssertTrue(color(app, newColour).waitForExistence(timeout: 3), "the recoloured swatch is in the toolbar: \(labels(colors))")
    XCTAssertEqual(selectedLabel(app, "color-swatch"), newColour)
    XCTAssertEqual(labels(colors), ["white", "orange", "blue", "pink", newColour])
    XCTAssertEqual(selectedLabel(app, "width-preset"), resized)
    XCTAssertEqual(labels(widths), ["2 pt", "5 pt", resized])

    // Relaunch: both rows and both selections survive.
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
    XCTAssertTrue(color(app, newColour).waitForExistence(timeout: 5), "colour \(newColour) survives a relaunch")
    XCTAssertEqual(labels(app.buttons.matching(identifier: "color-swatch")), ["white", "orange", "blue", "pink", newColour])
    XCTAssertEqual(selectedLabel(app, "color-swatch"), newColour)
    XCTAssertEqual(labels(app.buttons.matching(identifier: "width-preset")), ["2 pt", "5 pt", resized])
    XCTAssertEqual(selectedLabel(app, "width-preset"), resized)

    // The highlighter is its own toolbar tool (D5) with its own widths AND
    // colours; the pen's rows come back with the pen.
    app.buttons["tool-highlighter"].revealInToolbarAndTap(app)
    expectation(for: NSPredicate(format: "label == '3 pt'"), evaluatedWith: app.buttons.matching(identifier: "width-preset").firstMatch)
    waitForExpectations(timeout: 3)
    XCTAssertEqual(labels(app.buttons.matching(identifier: "width-preset")), ["3 pt", "5 pt", "8 pt"])
    XCTAssertFalse(labels(app.buttons.matching(identifier: "color-swatch")).contains(newColour), "the highlighter has its own colours")
    app.buttons["width-settings"].revealInToolbarAndTap(app)
    XCTAssertTrue(app.sliders["pen-width"].waitForExistence(timeout: 5))
    XCTAssertEqual(labels(app.buttons.matching(identifier: "width-option")), ["3 pt", "5 pt", "8 pt"])
    dismissPopover(app)
    // The pen's nib popover no longer offers the marker.
    app.buttons["tool-pen"].revealInToolbarAndTap(app)
    app.buttons["tool-pen"].revealInToolbarAndTap(app)
    XCTAssertTrue(app.segmentedControls["pen-nib"].buttons["fountain"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.segmentedControls["pen-nib"].buttons["marker"].exists)
    dismissPopover(app)
    expectation(for: NSPredicate(format: "label == '2 pt'"), evaluatedWith: app.buttons.matching(identifier: "width-preset").firstMatch)
    waitForExpectations(timeout: 3)
    XCTAssertEqual(labels(app.buttons.matching(identifier: "width-preset")), ["2 pt", "5 pt", resized])
    XCTAssertEqual(selectedLabel(app, "color-swatch"), newColour, "the pen's colour is back with the pen")

    // Remove the new colour from the colour popover: the selection moves to a neighbour.
    app.buttons["color-settings"].revealInToolbarAndTap(app)
    let remove = app.buttons["remove colour \(newColour)"]
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    dismissPopover(app)
    expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: color(app, newColour))
    waitForExpectations(timeout: 3)
    XCTAssertEqual(labels(app.buttons.matching(identifier: "color-swatch")), ["white", "orange", "blue", "pink"])
    XCTAssertEqual(selectedLabel(app, "color-swatch"), "pink")
  }
}
