import XCTest

/// Switching the pen's colour (swatches, the system colour picker) many times keeps the app responsive.
final class PenColorTests: InkTestCase {
  static let blank = ["-RAVENINK_PENCIL_ONLY", "0"]

  func testSwatchesTappedManyTimesKeepTheAppResponsive() throws {
    var r = try launch(extra: Self.blank)
    app.buttons["pen-button"].tap()
    XCTAssertTrue(app.sliders["pen-thickness"].waitForExistence(timeout: 5))
    // The app's swatches (ToolPresets.defaultColours).
    let hexes = ["F3F3F3", "F7B382", "FF6B5E", "56B8FF", "FF85C8", "6BDB7C"]
    for round in 0..<4 {
      for hex in hexes {
        app.buttons["pen-swatch-\(hex)"].tap()
        r = try readout(where: { $0.pen.hasSuffix("/\(hex)") }, "round \(round): swatch \(hex)", timeout: 8)
      }
    }
  }

  func testTheSystemColourPickerCanBeUsedAndTheAppStaysResponsive() throws {
    var r = try launch(extra: Self.blank)
    try XCTSkipIf(r.viewport.width < 700, "the picker is a popover on an iPad and a sheet on an iPhone: driven on the iPad")
    app.buttons["pen-button"].tap()
    XCTAssertTrue(app.sliders["pen-thickness"].waitForExistence(timeout: 5))
    let picker = app.descendants(matching: .any)["pen-color-picker"]
    XCTAssertTrue(picker.exists)
    picker.tap()
    XCTAssertTrue(app.buttons["Spectrum"].waitForExistence(timeout: 5))
    let frame = app.otherElements["UIColorPicker"].frame
    app.buttons["Spectrum"].tap()
    for k in 0..<14 {   // the spectrum's most saturated edge: the top row of hues (wide-gamut colours on a P3 screen)
      let p = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + 24 + CGFloat(k) * 24, dy: frame.minY + 118))
      p.tap()
    }
    r = try readout(where: { $0.pen != "" }, "responsive after the spectrum")
    try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/picker1.png"))
    // The sliders (a spectrum tap near the picker's edge can close it where the popover is smaller, as on the iPad Pro 11: open it again).
    if !app.buttons["Sliders"].waitForExistence(timeout: 3) {
      if !app.sliders["pen-thickness"].exists { app.buttons["pen-button"].tap() }
      app.descendants(matching: .any)["pen-color-picker"].tap()
      XCTAssertTrue(app.buttons["Sliders"].waitForExistence(timeout: 5), "the picker opens again")
    }
    app.buttons["Sliders"].tap()
    for k in 0..<10 {
      app.sliders["sliderRed"].adjust(toNormalizedSliderPosition: CGFloat(k % 2))
      app.sliders["sliderGreen"].adjust(toNormalizedSliderPosition: CGFloat((k + 1) % 2))
      app.sliders["sliderBlue"].adjust(toNormalizedSliderPosition: 0.5)
    }
    r = try readout(where: { _ in true }, "responsive after the sliders")
    try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/picker2.png"))
    try? app.debugDescription.write(toFile: "/tmp/pickertree2.txt", atomically: true, encoding: .utf8)
    r = try readout(where: { _ in true }, "responsive after opening the picker")
    _ = r
  }
}

extension PenColorTests {
  /// After colours were switched (swatches and the system picker) the toolbar and the page still answer.
  func testAfterSwitchingColoursToolbarAndPageStillAnswer() throws {
    var r = try launch(extra: Self.blank)
    try XCTSkipIf(r.viewport.width < 700, "the picker is a popover on an iPad and a sheet on an iPhone: driven on the iPad")
    for round in 0..<3 {
      app.buttons["pen-button"].tap()
      XCTAssertTrue(app.sliders["pen-thickness"].waitForExistence(timeout: 5), "round \(round): the pen popover")
      app.buttons["pen-swatch-FF6B5E"].tap()
      app.buttons["pen-swatch-56B8FF"].tap()
      app.descendants(matching: .any)["pen-color-picker"].tap()
      XCTAssertTrue(app.buttons["Sliders"].waitForExistence(timeout: 5))
      app.buttons["Sliders"].tap()
      app.sliders["sliderRed"].adjust(toNormalizedSliderPosition: 0.3 + CGFloat(round) * 0.2)
      var tries = 0
      while app.sliders["pen-thickness"].exists && tries < 3 {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.7)).tap()
        tries += 1
        usleep(600_000)
      }
      XCTAssertFalse(app.sliders["pen-thickness"].exists, "round \(round): the popover went away after \(tries) taps")
      app.buttons["lasso-button"].tap()
      r = try readout(where: { $0.tool == "lasso" }, "round \(round): the toolbar answers")
      app.buttons["pen-button"].tap()
      r = try readout(where: { $0.tool == "pen" }, "round \(round): back to the pen")
      app.buttons["pen-button"].tap()   // closes the popover the pen button opens when the pen is in hand
      usleep(600_000)
      let c = r.screenCentre
      var f = MultiTouch.Finger(start: CGPoint(x: c.x - 60, y: c.y), lift: 0)
      f.move(to: CGPoint(x: c.x + 60, y: c.y + 30), over: 0.4)
      MultiTouch.perform([f], settle: 0.5)
      r = try readout(where: { $0.strokes > round }, "round \(round): the page draws", timeout: 8)
    }
  }
}

extension PenColorTests {
  /// A saturated pick on a P3 screen is extended sRGB with components below 0 and above 1; the conversion trapped on it ("Not enough bits to
  /// represent the passed value": the app stops dead, under Xcode on that line). Before the fix this launch crashed.
  func testAWideGamutPickDoesNotCrashTheApp() throws {
    let r = try launch(extra: Self.blank + ["-RAVENINK_TEST_P3_PICK", "1"])
    XCTAssertTrue(r.pen.hasSuffix("/00FF00"), "the wide-gamut green became sRGB green: \(r.pen)")
    app.buttons["pen-button"].tap()
    XCTAssertTrue(app.sliders["pen-thickness"].waitForExistence(timeout: 5))
    app.buttons["pen-swatch-FF6B5E"].tap()
    _ = try readout(where: { $0.pen.hasSuffix("/FF6B5E") }, "and the app answers")
  }
}
