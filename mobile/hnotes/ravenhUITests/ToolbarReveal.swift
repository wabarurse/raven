import XCTest

extension XCUIElement {
  /// The notebook tool row is a horizontal scroll view: on a phone (more so
  /// with the UI-test buttons leading it) the pen and image controls sit past
  /// the right edge. Drag the row along its own height until this control is
  /// hittable, then tap it — the way a user reaches it.
  func revealInToolbarAndTap(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(waitForExistence(timeout: 5), "\(identifier) exists", file: file, line: line)
    let width = app.frame.width
    // `isHittable` itself fails on an off-screen control: check the frame.
    let onScreen = { self.frame.minX >= 0 && self.frame.maxX <= width }
    for _ in 0..<8 where !onScreen() {
      let f = frame
      let origin = app.coordinate(withNormalizedOffset: .zero)
      let (from, to): (CGFloat, CGFloat) = f.midX > width / 2 ? (0.75, 0.25) : (0.25, 0.75)
      origin.withOffset(CGVector(dx: width * from, dy: f.midY))
        .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: width * to, dy: f.midY)))
    }
    XCTAssertTrue(onScreen(), "\(identifier) scrolled into view: \(frame)", file: file, line: line)
    tap()
  }
}
