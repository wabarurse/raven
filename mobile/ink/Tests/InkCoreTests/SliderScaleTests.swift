import XCTest
@testable import InkCore

final class SliderScaleTests: XCTestCase {
  func testTheEndsAndTheRoundTrip() {
    let s = PenConfiguration.thicknessScale
    XCTAssertEqual(s.value(at: 0), 0.4, accuracy: 1e-12)
    XCTAssertEqual(s.value(at: 1), 16, accuracy: 1e-9)
    for v in [0.4, 0.8, 1, 2.2, 3, 7, 16] {
      XCTAssertEqual(s.value(at: s.position(of: v)), v, accuracy: 1e-9)
    }
    XCTAssertEqual(s.value(at: -3), 0.4, accuracy: 1e-12, "clamped")
    XCTAssertEqual(s.value(at: 9), 16, accuracy: 1e-9)
    XCTAssertEqual(s.position(of: 100), 1, accuracy: 1e-12)
    XCTAssertEqual(s.position(of: .nan), 0, accuracy: 1e-12)
  }

  func testWritingThicknessesHaveMostOfTheTravel() {
    let log = PenConfiguration.thicknessScale
    let linear = SliderScale.linear(PenConfiguration.thicknessRange)
    let logShare = log.position(of: 3) - log.position(of: 1)
    let linearShare = linear.position(of: 3) - linear.position(of: 1)
    XCTAssertGreaterThan(logShare, 0.29, "1-3 units take about 30 % of the logarithmic slider")
    XCTAssertLessThan(linearShare, 0.13, "and took 13 % of the linear one")
    let step = log.value(at: log.position(of: 1) + 0.01) - 1
    XCTAssertLessThan(step, 0.1, "a 1 % step near 1 unit changes the thickness by under a tenth of a unit")
  }

  func testMonotoneAndLinearBehavesLinearly() {
    let s = PenConfiguration.thicknessScale
    var last = 0.0
    for i in 0...100 {
      let v = s.value(at: Double(i) / 100)
      XCTAssertGreaterThanOrEqual(v, last)
      last = v
    }
    let l = SliderScale.linear(2...4)
    XCTAssertEqual(l.value(at: 0.25), 2.5, accuracy: 1e-12)
    XCTAssertEqual(l.position(of: 3), 0.5, accuracy: 1e-12)
  }
}
