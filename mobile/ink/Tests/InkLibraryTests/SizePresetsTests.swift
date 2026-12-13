import XCTest
import InkCore
@testable import InkLibrary

final class SizePresetsTests: XCTestCase {
  let range = PenConfiguration.thicknessRange
  let defaults = [1.0, 2.2]

  func testExactlyTwoSizesWhateverWasStored() {
    XCTAssertEqual(SizePresets.normalised(nil, defaults: defaults, keeping: nil, range: range), [1.0, 2.2], "nothing stored: the defaults")
    XCTAssertEqual(SizePresets.normalised([3.0], defaults: defaults, keeping: nil, range: range), [3.0, 1.0], "one stored: filled from the defaults")
    XCTAssertEqual(SizePresets.normalised([0.5, 4.0], defaults: defaults, keeping: nil, range: range), [0.5, 4.0])
  }

  func testThreeStoredSizesBecomeTwoKeepingTheOneInHandAndTheNearestOther() {
    let three = [1.0, 2.2, 4.5]
    XCTAssertEqual(SizePresets.normalised(three, defaults: defaults, keeping: 4.5, range: range), [2.2, 4.5], "thick in hand: it and the nearest")
    XCTAssertEqual(SizePresets.normalised(three, defaults: defaults, keeping: 1.0, range: range), [1.0, 2.2])
    XCTAssertEqual(SizePresets.normalised(three, defaults: defaults, keeping: 2.2, range: range), [1.0, 2.2])
    XCTAssertEqual(SizePresets.normalised(three, defaults: defaults, keeping: nil, range: range).count, 2)
  }

  func testStoredValuesAreClampedAndJunkDropped() {
    XCTAssertEqual(SizePresets.normalised([-5, 99], defaults: defaults, keeping: nil, range: range), [range.lowerBound, range.upperBound])
    XCTAssertEqual(SizePresets.normalised([.nan, .infinity], defaults: defaults, keeping: nil, range: range), [1.0, 2.2])
  }

  func testSelectionToleratesSliderNoise() {
    XCTAssertTrue(SizePresets.isSelected(2.2, current: 2.2000001))
    XCTAssertTrue(SizePresets.isSelected(40, current: 40.5))
    XCTAssertFalse(SizePresets.isSelected(1.0, current: 2.2))
  }
}
