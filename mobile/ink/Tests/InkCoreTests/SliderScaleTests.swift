import XCTest
@testable import InkCore

final class SliderScaleTests: XCTestCase {
  func testTheEndsAndTheRoundTrip() {
    let s = SliderScale.logarithmic(0.4...16)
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

  /// On step 3's 0.1...5 the linear slider gives the writing thicknesses more travel than a logarithmic one would (it was the
  /// other way round on the old 0.4...16, hence the logarithmic scale then).
  func testWritingThicknessesHaveMostOfTheTravel() {
    let pen = PenConfiguration.thicknessScale
    XCTAssertEqual(pen.curve, .linear)
    XCTAssertEqual(pen.value(at: 0), 0.1, accuracy: 1e-12)
    XCTAssertEqual(pen.value(at: 1), 5, accuracy: 1e-12)
    let share = pen.position(of: 3) - pen.position(of: 1)
    let logShare = SliderScale.logarithmic(PenConfiguration.thicknessRange).position(of: 3) - SliderScale.logarithmic(PenConfiguration.thicknessRange).position(of: 1)
    XCTAssertGreaterThan(share, 0.4, "1-3 units take 41 % of the slider")
    XCTAssertLessThan(logShare, share)
    XCTAssertEqual(pen.position(of: 2.2), 0.428, accuracy: 0.001, "the default sits where it does on step 3's slider")
    let step = pen.value(at: pen.position(of: 1) + 0.01) - 1
    XCTAssertLessThan(step, 0.1, "a 1 % step near 1 unit changes the thickness by under a tenth of a unit")
    let old = SliderScale.logarithmic(0.4...16)
    XCTAssertGreaterThan(old.position(of: 3) - old.position(of: 1), 0.29, "on 0.4...16 the logarithmic scale gave 1-3 units 30 %")
  }

  func testMonotoneAndLinearBehavesLinearly() {
    let s = EraserConfiguration.sizeScale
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
