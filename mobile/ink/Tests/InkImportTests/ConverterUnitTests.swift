import XCTest
import InkCore
@testable import InkImport

final class StrokeConverterTests: XCTestCase {
  let converter = StrokeConverter(scale: 1)

  func pts(_ n: Int, dx: Double = 5) -> DecodedStroke {
    DecodedStroke(ink: .pen, color: RGBA(1, 1, 1, 1), points: (0..<n).map { DecodedPoint(x: Double($0) * dx, y: Double($0 % 2), width: 4, height: 4) })
  }

  func testNodeCountsFollowTheChainRule() {
    XCTAssertEqual(converter.nodes(of: pts(1)).nodes.count, 1)
    XCTAssertEqual(converter.nodes(of: pts(2)).nodes.count, 3)
    XCTAssertEqual(converter.nodes(of: pts(3)).nodes.count, 3)
    XCTAssertEqual(converter.nodes(of: pts(4)).nodes.count, 5)
    XCTAssertEqual(converter.nodes(of: pts(10)).nodes.count, 2 * 8 + 1)
  }

  func testTheChainIsOddSoItIsWholeSegments() {
    for n in 2...30 { XCTAssertEqual(converter.nodes(of: pts(n)).nodes.count % 2, 1, "\(n) points") }
  }

  func testEndsAreTheFirstAndLastPoint() {
    let nodes = converter.nodes(of: pts(8)).nodes
    XCTAssertEqual(nodes.first!.x, 0)
    XCTAssertEqual(nodes.last!.x, 35)
  }

  func testTheCurveStaysInsideTheHullOfThePoints() {
    let stroke = pts(12)
    let nodes = converter.nodes(of: stroke).nodes
    XCTAssertTrue(nodes.allSatisfy { $0.x >= 0 && $0.x <= 55 && $0.y >= 0 && $0.y <= 1 })
  }

  func testScaleAndOriginMapNaturalPointsToPageUnits() {
    let c = StrokeConverter(scale: 0.5, origin: Vec2(10, 0))
    let nodes = c.nodes(of: pts(3, dx: 100)).nodes
    XCTAssertEqual(nodes.first!.x, -10)
    XCTAssertEqual(nodes.last!.x, 90)
  }

  func testRadiusIsHalfTheDrawnDiameterTimesScale() {
    let c = StrokeConverter(scale: 0.5)
    let r = c.nodes(of: pts(5)).nodes[2].r
    XCTAssertEqual(Double(r), ImportCalibration.drawnDiameter(ink: .pen, size: 4) / 2 * 0.5, accuracy: 1e-6)
  }

  func testPointsCloserThanTheSpacingMergeButTheEndStays() {
    let stroke = DecodedStroke(ink: .pen, color: RGBA(1, 1, 1, 1), points: [
      DecodedPoint(x: 0, y: 0, width: 4, height: 4), DecodedPoint(x: 0.05, y: 0, width: 5, height: 5), DecodedPoint(x: 10, y: 0, width: 4, height: 4), DecodedPoint(x: 10.05, y: 0, width: 4, height: 4)])
    let nodes = converter.nodes(of: stroke).nodes
    XCTAssertEqual(nodes.count, 3)
    XCTAssertEqual(nodes.last!.x, 10.05, accuracy: 1e-4, "the pen's last position is kept")
  }

  func testADotIsOneNode() {
    let nodes = converter.nodes(of: pts(1)).nodes
    XCTAssertEqual(Stroke(id: StrokeID(1), color: InkColor(hex: 0), nodes: nodes).segmentCount, 1)
  }

  func testNonFinitePointsAreSkippedAndAllNonFiniteIsReported() {
    var s = pts(5)
    s.points[2].x = .nan
    XCTAssertEqual(converter.nodes(of: s).nodes.count, 5)
    for i in s.points.indices { s.points[i].y = .infinity }
    XCTAssertEqual(converter.nodes(of: s).dropped, .notFinite)
    XCTAssertEqual(converter.nodes(of: DecodedStroke(ink: .pen, color: RGBA(0, 0, 0, 1), points: [])).dropped, .noPoints)
  }

  func testTheMarkerIsTranslucentAndPenIsNot() {
    let marker = DecodedStroke(ink: .marker, color: RGBA(1, 1, 0, 1), points: [])
    XCTAssertEqual(Double(converter.color(of: marker).alpha) / 255, ImportCalibration.markerAlpha, accuracy: 0.01)
    XCTAssertEqual(converter.color(of: pts(2)).alpha, 255)
  }

  func testWideGamutColoursAreClamped() {
    let c = converter.color(of: DecodedStroke(ink: .pen, color: RGBA(-0.5, 1.02, -0.3, 1), points: []))
    XCTAssertEqual(c.red, 0)
    XCTAssertEqual(c.green, 255)
  }
}

final class NaturalWidthTests: XCTestCase {
  func testAPreviewOfALetterPageGivesItsWidth() {
    let r = NaturalWidthEstimator.estimate(previewPixels: (1640, 2122), deviceShortSide: nil, isInfinite: false)
    XCTAssertEqual(r.width, 820)
    XCTAssertEqual(r.source, .preview)
  }

  func testAPreviewThatIsNotLetterShapedIsNotBelieved() {
    XCTAssertEqual(NaturalWidthEstimator.estimate(previewPixels: (1640, 1640), deviceShortSide: nil, isInfinite: false).source, .fallback)
  }

  func testInfiniteIgnoresThePreview() {
    XCTAssertEqual(NaturalWidthEstimator.estimate(previewPixels: (1640, 2122), deviceShortSide: nil, isInfinite: true).source, .fallback)
  }

  func testTheDeviceIsUsedWhenThereIsNoPreview() {
    let r = NaturalWidthEstimator.estimate(previewPixels: nil, deviceShortSide: 834, isInfinite: false)
    XCTAssertEqual(r.width, 802)
    XCTAssertEqual(r.source, .device)
  }

  func testAPhoneIsNotBelievedAndTheConstantIsUsed() {
    let r = NaturalWidthEstimator.estimate(previewPixels: nil, deviceShortSide: 390, isInfinite: false)
    XCTAssertEqual(r.width, ImportCalibration.defaultNaturalWidth)
    XCTAssertEqual(r.source, .fallback)
  }

  func testThePNGHeaderIsRead() {
    let png = makePNG(width: 33, height: 17)
    XCTAssertEqual(ImageHeader.pixelSize(of: png)?.width, 33)
    XCTAssertEqual(ImageHeader.pixelSize(of: png)?.height, 17)
    XCTAssertNil(ImageHeader.pixelSize(of: Data([1, 2, 3])))
  }
}

final class PageFitterTests: XCTestCase {
  func testNoContentIsALetterPage() {
    let t = PageFitter.tiles(content: nil, infinite: false)
    XCTAssertEqual(t.count, 1)
    XCTAssertTrue(t[0].isLetter)
    XCTAssertEqual(t[0].size, Vec2(612, 792))
  }

  func testInkInsideALetterPageKeepsIt() {
    XCTAssertTrue(PageFitter.tiles(content: Rect(x: 10, y: 10, width: 500, height: 700), infinite: false)[0].isLetter)
  }

  func testInkPastTheEdgeGrowsAPagedPage() {
    let t = PageFitter.tiles(content: Rect(x: 10, y: 10, width: 800, height: 1200), infinite: false)
    XCTAssertEqual(t.count, 1)
    XCTAssertFalse(t[0].isLetter)
    XCTAssertGreaterThanOrEqual(t[0].rect.maxX, 810)
    XCTAssertGreaterThanOrEqual(t[0].rect.maxY, 1210)
    XCTAssertEqual(t[0].origin, .zero)
  }

  func testInkAboveAndLeftOfThePageMovesTheOrigin() {
    let t = PageFitter.tiles(content: Rect(x: -100, y: -50, width: 300, height: 300), infinite: false)[0]
    XCTAssertLessThanOrEqual(t.origin.x, -100)
    XCTAssertLessThanOrEqual(t.origin.y, -50)
    // the origin sits on the grid, so the ruling stays aligned with the ink
    let pitch = PageFitter.pitch()
    XCTAssertEqual((t.origin.x / pitch).rounded(), t.origin.x / pitch, accuracy: 1e-9)
  }

  func testAnInfiniteCanvasIsOnePageOfItsContentPlusMargin() {
    let t = PageFitter.tiles(content: Rect(x: 1000, y: 2000, width: 2000, height: 1500), infinite: true)
    XCTAssertEqual(t.count, 1)
    XCTAssertTrue(t[0].rect.contains(Vec2(1000, 2000)) && t[0].rect.contains(Vec2(3000, 3500)))
    XCTAssertLessThan(t[0].size.x, 2000 + 2 * 60)
  }

  func testASmallInfiniteCanvasIsAtLeastLetter() {
    let t = PageFitter.tiles(content: Rect(x: 100, y: 100, width: 50, height: 50), infinite: true)[0]
    XCTAssertGreaterThanOrEqual(t.size.x, 612)
    XCTAssertGreaterThanOrEqual(t.size.y, 792)
    XCTAssertTrue(t.rect.contains(Vec2(125, 125)))
  }

  func testACanvasPastTheCapIsTiledAndTheTilesCoverTheContent() {
    let content = Rect(x: 0, y: 0, width: 5000, height: 3000)
    let tiles = PageFitter.tiles(content: content, infinite: true, cap: 2000)
    XCTAssertGreaterThan(tiles.count, 1)
    XCTAssertTrue(tiles.allSatisfy { $0.size.x <= 2000 && $0.size.y <= 2000 })
    let union = tiles.dropFirst().reduce(tiles[0].rect) { $0.union($1.rect) }
    XCTAssertTrue(union.contains(Vec2(0, 0)) && union.contains(Vec2(5000, 3000)))
    let area = tiles.reduce(0.0) { $0 + $1.size.x * $1.size.y }
    XCTAssertEqual(area, union.width * union.height, accuracy: 1, "no overlap, no gap")
  }
}
