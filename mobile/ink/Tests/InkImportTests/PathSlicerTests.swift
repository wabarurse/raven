import XCTest
@testable import InkImport

final class PathSlicerTests: XCTestCase {
  func points(_ n: Int) -> [DecodedPoint] { (0..<n).map { DecodedPoint(x: Double($0) * 10, y: 0, width: 4, height: 4) } }

  func testTheWholePathIsOneRun() {
    let runs = PathSlicer.runs(of: points(5), visible: [0...4])
    XCTAssertEqual(runs.count, 1)
    XCTAssertEqual(runs[0].count, 5)
  }

  func testTwoVisibleStretchesAreTwoRuns() {
    let runs = PathSlicer.runs(of: points(40), visible: [0...11, 25...39])
    XCTAssertEqual(runs.map { $0.count }, [12, 15])
  }

  func testFractionalEndsGetInterpolatedPoints() {
    let runs = PathSlicer.runs(of: points(10), visible: [1.5...4.25])
    XCTAssertEqual(runs[0].count, 5)   // 1.5, 2, 3, 4, 4.25
    XCTAssertEqual(runs[0].first!.x, 15, accuracy: 1e-9)
    XCTAssertEqual(runs[0].last!.x, 42.5, accuracy: 1e-9)
  }

  func testNothingVisibleIsNoRun() {
    XCTAssertTrue(PathSlicer.runs(of: points(5), visible: [10...12]).isEmpty)
  }

  func testNoPointsNoRuns() {
    XCTAssertTrue(PathSlicer.runs(of: [], visible: [0...1]).isEmpty)
  }
}
