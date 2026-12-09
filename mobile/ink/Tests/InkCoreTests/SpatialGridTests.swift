import XCTest
@testable import InkCore

final class SpatialGridTests: XCTestCase {
  func testQueryFindsEverythingThatTouchesAndNeverDuplicates() {
    var grid = SpatialGrid(size: Vec2(595, 842), cellSize: 32)
    XCTAssertEqual(grid.columns, 19)
    XCTAssertEqual(grid.rows, 27)
    var rng = SplitMix64(seed: 3)
    var boxes: [Rect] = []
    for i in 0..<500 {
      let b = Rect(x: rng.uniform(-20, 600), y: rng.uniform(-20, 850), width: rng.uniform(1, 90), height: rng.uniform(1, 90))
      boxes.append(b)
      grid.insert(UInt32(i), bounds: b)
    }
    for _ in 0..<60 {
      let q = Rect(x: rng.uniform(0, 500), y: rng.uniform(0, 750), width: rng.uniform(5, 200), height: rng.uniform(5, 200))
      let found = grid.items(in: q)
      XCTAssertEqual(found, Array(Set(found)).sorted(), "ascending, no duplicates")
      let foundSet = Set(found)
      for (i, b) in boxes.enumerated() where b.intersects(q) { XCTAssertTrue(foundSet.contains(UInt32(i)), "item \(i) overlaps the query") }
    }
  }

  func testItemsOutsideThePageStayFindableInTheBorderCells() {
    var grid = SpatialGrid(size: Vec2(100, 100), cellSize: 32)
    grid.insert(7, bounds: Rect(x: -50, y: -50, width: 10, height: 10))
    grid.insert(8, bounds: Rect(x: 400, y: 400, width: 10, height: 10))
    XCTAssertTrue(grid.items(in: Rect(x: 0, y: 0, width: 20, height: 20)).contains(7))
    XCTAssertTrue(grid.items(in: Rect(x: 80, y: 80, width: 20, height: 20)).contains(8))
  }

  func testCellRangesAreStableForSmallMoves() {
    let grid = SpatialGrid(size: Vec2(595, 842), cellSize: 32)
    let a = grid.cellRange(for: Rect(x: 100, y: 100, width: 50, height: 50))
    let b = grid.cellRange(for: Rect(x: 101, y: 101, width: 50, height: 50))
    XCTAssertEqual(a, b)
    XCTAssertEqual(a.cellCount, (a.maxX - a.minX + 1) * (a.maxY - a.minY + 1))
  }
}
