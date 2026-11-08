import XCTest

/// GoodNotes-style pen presets (round 3): the colour swatches and the width
/// presets are separate toolbar rows — picking one leaves the other alone. Add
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

    // Popover: add a colour, recolour it with the wheel, resize the width.
    app.buttons["pen-settings"].revealInToolbarAndTap(app)
    let add = app.buttons["add-color"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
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
    // The width slider sits below the wheel; scroll the popover to it first.
    let slider = app.sliders["pen-width"]
    XCTAssertTrue(slider.waitForExistence(timeout: 3))
    // Drag from the hex readout (not the wheel, whose drag picks a colour).
    // isHittable is true while the slider is still half clipped by the popover's
    // bottom edge (and a drag there lands on the dismiss region), so compare frames.
    let popover = app.popovers.firstMatch
    func sliderInside() -> Bool { slider.frame.maxY + 8 <= popover.frame.maxY }
    for _ in 0..<4 where !sliderInside() {
      let start = hex.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)))
    }
    XCTAssertTrue(sliderInside(), "the width slider is inside the popover: \(app.debugDescription)")
    slider.adjust(toNormalizedSliderPosition: 0.65)
    // The selected (third) width follows the slider.
    let thirdWidth = app.buttons.matching(identifier: "width-option").element(boundBy: 2)
    expectation(for: NSPredicate(format: "label != '10 pt' AND label ENDSWITH ' pt'"), evaluatedWith: thirdWidth)
    waitForExpectations(timeout: 3)
    let resized = thirdWidth.label
    XCTAssertTrue(thirdWidth.isSelected, "the resized width is the one in hand: \(app.debugDescription)")
    XCTAssertEqual(labels(app.buttons.matching(identifier: "width-option")).count, 3)
    shot(app, "pen-popover")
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

    // The highlighter has its own widths; the colour row stays.
    app.buttons["pen-settings"].revealInToolbarAndTap(app)
    let marker = app.segmentedControls["pen-nib"].buttons["marker"]
    XCTAssertTrue(marker.waitForExistence(timeout: 5))
    marker.tap()
    expectation(for: NSPredicate(format: "label == '3 pt'"), evaluatedWith: app.buttons.matching(identifier: "width-option").firstMatch)
    waitForExpectations(timeout: 3)
    XCTAssertEqual(labels(app.buttons.matching(identifier: "width-option")), ["3 pt", "5 pt", "8 pt"])
    app.segmentedControls["pen-nib"].buttons["fountain"].tap()
    XCTAssertEqual(labels(app.buttons.matching(identifier: "width-option")), ["2 pt", "5 pt", resized])

    // Remove the new colour from the popover: the selection moves to a neighbour.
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
