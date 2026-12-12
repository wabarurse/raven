import XCTest
@testable import InkCore

/// The pen colour the system colour picker hands over is extended sRGB: a saturated pick on a wide-gamut (Display P3) screen has components
/// below 0 and above 1. The app used `UInt8((v * 255).rounded())` on them, a fatal error ("Not enough bits to represent the passed value"): under Xcode
/// the app stops dead on that line and is "completely unresponsive" (owner, #155).
final class InkColorTests: XCTestCase {
  func testAWideGamutPickIsClampedNotTrapped() {
    // Display P3 green, red and a blue, as `UIColor(Color(.displayP3, ...)).getRed` returns them (measured on the simulator).
    let green = InkColor(extendedRed: -0.5116420984268188, green: 1.0182716846466064, blue: -0.31062406301498413)
    XCTAssertEqual([green.red, green.green, green.blue], [0, 255, 0])
    let red = InkColor(extendedRed: 1.0930908918380737, green: -0.22684034705162048, blue: -0.15007957816123962)
    XCTAssertEqual([red.red, red.green, red.blue], [255, 0, 0])
    let blue = InkColor(extendedRed: -0.0821693018078804, green: 0.20448356866836548, blue: 1.0409218072891235)
    XCTAssertEqual([blue.red, blue.green, blue.blue], [0, 52, 255])
  }

  func testNonFiniteComponentsAndTheRangeEnds() {
    let odd = InkColor(extendedRed: .nan, green: .infinity, blue: -.infinity)
    XCTAssertEqual([odd.red, odd.green, odd.blue, odd.alpha], [0, 0, 0, 255])
    let ends = InkColor(extendedRed: 0, green: 1, blue: 0.5)
    XCTAssertEqual([ends.red, ends.green, ends.blue], [0, 255, 128])
  }

  func testEveryInRangeColourRoundTripsThroughTheSwatchSide() {
    for hex: UInt32 in [0xF3F3F3, 0xFF6B5E, 0x56B8FF, 0x000000, 0xFFFFFF] {
      let c = InkColor(hex: hex)
      let back = InkColor(extendedRed: Double(c.red) / 255, green: Double(c.green) / 255, blue: Double(c.blue) / 255)
      XCTAssertEqual(back, c)
    }
  }
}
