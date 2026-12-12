import XCTest

/// Apple's native edit menu (the lasso's options and "paste"), as the tests find and tap it: shared by the lasso's and the images' tests.
extension InkTestCase {
  /// The titles of the system edit menu's entries (Apple's native floating bar: the lasso's options and "paste").
  static let menuTitles = ["Cut", "Copy", "Delete", "Duplicate", "Take Screenshot", "Share", "Crop", "Deselect", "Paste"]

  /// An entry of the native menu, found by its title whatever the system calls the element (menu item or button).
  func menuEntry(_ title: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", title, title)).firstMatch
  }

  /// The native menu's frame (view points): the union of the entries on show; zero when none is.
  var menuFrame: CGRect {
    Self.menuTitles.map { menuEntry($0) }.filter { $0.exists }.map { $0.frame }.reduce(CGRect.null) { $0.union($1) }.nilIfNull ?? .zero
  }

  /// Taps an entry of the native menu, paging through its "›" (Forward) overflow when the bar cannot show it.
  func tapMenuEntry(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    revealMenuEntry(title, file: file, line: line).tap()
  }

  /// An entry of the native menu on show, paging through its "›" (Forward) overflow when the bar cannot show it.
  @discardableResult
  func revealMenuEntry(_ title: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    let entry = menuEntry(title)
    var pages = 0
    while !entry.waitForExistence(timeout: 2) && pages < 4 {
      let more = app.buttons["Forward"]   // the bar's "›" (its accessibility label)
      guard more.exists else { break }
      more.tap()
      pages += 1
    }
    XCTAssertTrue(entry.exists, "\(title) is in the native menu", file: file, line: line)
    return entry
  }
}

extension CGRect {
  var nilIfNull: CGRect? { isNull ? nil : self }
}
