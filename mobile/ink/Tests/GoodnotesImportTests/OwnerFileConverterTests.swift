import CoreGraphics
import ImageIO
import XCTest
import GoodnotesDecoder
import InkCore
@testable import GoodnotesImport

final class ShapeAndStretchConversionTests: XCTestCase {
  let geometry = PageGeometry(scale: 0.5, size: Vec2(561, 726))
  let ink = GNColor(0.2, 0.2, 0.2, 1)

  func convert(_ content: GNContent, _ converter: ContentConverter) -> ConvertedPageContent {
    var out = ConvertedPageContent()
    converter.convert(content, geometry: geometry, mint: IdentityMint(), into: &out)
    return out
  }

  func testAPolylineKeepsItsCornersAtThePensDiameter() {
    let rectangle = GNPolyline(color: ink, points: [GNPoint(100, 100), GNPoint(100, 300), GNPoint(300, 300), GNPoint(300, 100), GNPoint(100, 100)], width: 1.3)
    let out = convert(.polyline(rectangle), PolylineConverter())
    XCTAssertEqual(out.strokes.count, 1)
    let nodes = out.strokes[0].nodes
    XCTAssertEqual(nodes.first, StrokeNode(x: 50, y: 50, r: 0.325))
    XCTAssertEqual(nodes.last, StrokeNode(x: 50, y: 50, r: 0.325), "closed: it ends where it began")
    for corner in [(50.0, 150.0), (150.0, 150.0), (150.0, 50.0)] {
      XCTAssertTrue(nodes.contains { Double($0.x) == corner.0 && Double($0.y) == corner.1 }, "corner \(corner) is a node, so it stays sharp")
    }
    XCTAssertTrue(nodes.allSatisfy { $0.r == 0.325 })
  }

  func testACircleIsAClosedStrokeOnTheOutlineAndTheEllipsesTurnIsApplied() {
    let circle = GNEllipse(color: ink, center: GNPoint(400, 300), radii: GNPoint(60, 60), angle: -0.0156, width: 1.3)
    let out = convert(.ellipse(circle), EllipseConverter())
    let nodes = out.strokes[0].nodes
    XCTAssertEqual(nodes.count % 2, 1)
    XCTAssertEqual(nodes.first, nodes.last)
    for (i, n) in nodes.enumerated() {
      let d = Double(hypot(n.x - 200, n.y - 150))
      if i % 2 == 0 { XCTAssertEqual(d, 30, accuracy: 0.001, "an end node lies on the circle (radius 60 x scale 0.5)") } else { XCTAssertGreaterThan(d, 30, "a control lies outside it") }
    }
    let ellipse = GNEllipse(color: ink, center: GNPoint(400, 300), radii: GNPoint(100, 40), angle: .pi / 2, width: 1.3)
    let turned = convert(.ellipse(ellipse), EllipseConverter()).strokes[0].nodes.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element }
    let xs = turned.map { $0.x }, ys = turned.map { $0.y }
    XCTAssertEqual(Double(xs.max()! - xs.min()!), 40, accuracy: 0.5, "turned a quarter, the long radius is vertical")
    XCTAssertEqual(Double(ys.max()! - ys.min()!), 100, accuracy: 0.5)
  }

  func testAPictureStretchedOnThePageIsStoredAtTheFramesProportion() throws {
    let data = makeImage(width: 335, height: 400)
    let out = convert(.image(GNImage(data: data, center: GNPoint(500, 100), size: GNPoint(454, 18))), ImageConverter())
    XCTAssertEqual(out.images.count, 1)
    let image = out.images[0]
    XCTAssertNotEqual(out.assets.keys.first.map { String(describing: $0) }, String(describing: AssetHash.id(of: data)), "a new file, not the original")
    XCTAssertEqual(Double(image.pixelWidth) / Double(image.pixelHeight), 454.0 / 18.0, accuracy: 0.3)
    XCTAssertTrue(out.notes.contains { $0.contains("stretched") }, "\(out.notes)")
    let stored = try XCTUnwrap(out.assets[image.asset])
    XCTAssertEqual(ImageConverter.pixelSize(of: stored)?.width, image.pixelWidth)
    XCTAssertEqual(ImageConverter.pixelSize(of: stored)?.height, image.pixelHeight)
  }

  func testAPictureWithinTheToleranceKeepsItsFileAndAnotherProportionIsNotTouchedTwice() {
    let data = makeImage(width: 400, height: 300)
    let near = convert(.image(GNImage(data: data, center: GNPoint(500, 100), size: GNPoint(400, 304))), ImageConverter())
    XCTAssertEqual(near.assets.count, 1)
    XCTAssertNotNil(near.assets[AssetHash.id(of: data)], "1.3 % off: the original file")
    XCTAssertTrue(near.notes.isEmpty)
    let far = convert(.image(GNImage(data: data, center: GNPoint(500, 100), size: GNPoint(400, 240))), ImageConverter())
    XCTAssertNil(far.assets[AssetHash.id(of: data)], "25 % off: resampled")
  }

  func testTheSameFileConvertsToTheSameBytesEveryTime() {
    let data = makeImage(width: 335, height: 400)
    let a = convert(.image(GNImage(data: data, center: GNPoint(500, 100), size: GNPoint(454, 18))), ImageConverter())
    let b = convert(.image(GNImage(data: data, center: GNPoint(500, 100), size: GNPoint(454, 18))), ImageConverter())
    XCTAssertEqual(a.assets, b.assets, "a rerun must find the same asset hash")
  }
}
