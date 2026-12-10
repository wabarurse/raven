import XCTest
@testable import InkCore

final class SampleContentTests: XCTestCase {
  func generate(seed: UInt64, count: Int = 300) -> [Stroke] {
    var next: UInt64 = 0
    return HandwritingGenerator(seed: seed).strokes(count: count, in: Rect(x: 30, y: 30, width: 552, height: 732)) { next += 1; return StrokeID(next) }
  }

  func testSameSeedSameStrokesDifferentSeedDifferent() {
    XCTAssertEqual(generate(seed: 42), generate(seed: 42))
    XCTAssertNotEqual(generate(seed: 42), generate(seed: 43))
    var a = SplitMix64(seed: 1), b = SplitMix64(seed: 1)
    XCTAssertEqual((0..<10).map { _ in a.next() }, (0..<10).map { _ in b.next() })
    var zero = SplitMix64(seed: 0)
    XCTAssertEqual(zero.next(), 0xE220_A839_7B1D_CDAF, "the published SplitMix64 first output for seed 0")
  }

  func testStrokesAreCountedInsideTheAreaAndSegmentsAreSmall() {
    for count in [300, 3000, 10000] {
      let strokes = generate(seed: 7, count: count)
      XCTAssertEqual(strokes.count, count)
      XCTAssertEqual(Set(strokes.map { $0.id }).count, count)
      var box = strokes[0].bounds!
      var longest = 0.0
      for s in strokes {
        XCTAssertEqual(s.nodes.count % 2, 1, "an odd node count: whole segments")
        XCTAssertEqual(s.segmentCount, HandwritingGenerator.pointsPerStroke - 2)
        box = box.union(s.bounds!)
        for seg in s.segments { longest = max(longest, Double(hypot(seg.c.x - seg.a.x, seg.c.y - seg.a.y))) }
        for n in s.nodes { XCTAssertGreaterThan(n.r, 0.1) }
      }
      XCTAssertGreaterThanOrEqual(box.minX, 10, "count \(count)")
      XCTAssertLessThanOrEqual(box.maxX, PageSize.letter.x - 10)
      XCTAssertGreaterThanOrEqual(box.minY, 10)
      XCTAssertLessThanOrEqual(box.maxY, PageSize.letter.y - 10)
      XCTAssertLessThan(longest, 30, "short segments keep each quad small")
    }
  }

  func testFillAndCalibrationLeaveTheTopForTheCalibration() {
    let store = StrokeStore()
    let page = Page(paper: PaperTemplate.blank.makePaper())
    SampleContent.fillWithHandwriting(page: page, count: 3000, seed: 5, store: store, reservingTop: CalibrationContent.bottom)
    SampleContent.addCalibration(to: page, store: store)
    let p = store.strokes(on: page.id)!
    XCTAssertEqual(p.count, 3000 + CalibrationContent.strokes { StrokeID(0) }.count)
    for s in p.strokes.prefix(3000) { XCTAssertGreaterThan(s.bounds!.minY, CalibrationContent.bottom, "handwriting stays below the calibration") }
    // Filling again replaces rather than piles up.
    SampleContent.fillWithHandwriting(page: page, count: 10, seed: 5, store: store)
    XCTAssertEqual(store.strokeCount(on: page.id), 10)
  }

  func testCalibrationBarsHaveTheirStatedWidthOnThePage() {
    let strokes = CalibrationContent.strokes { StrokeID(1) }
    for bar in CalibrationContent.horizontalBars {
      let mid = Vec2((bar.from + bar.to) / 2, bar.y)
      let hit = strokes.contains { StrokeGeometry.signedDistance($0, to: mid) < -bar.width / 2 + 1e-6 && StrokeGeometry.signedDistance($0, to: mid + Vec2(0, bar.width / 2 + 0.01)) > 0 }
      XCTAssertTrue(hit, "the bar at y=\(bar.y) is \(bar.width) wide")
    }
    XCTAssertLessThanOrEqual(strokes.compactMap { $0.bounds?.maxY }.max() ?? 0, CalibrationContent.bottom)
  }
}
