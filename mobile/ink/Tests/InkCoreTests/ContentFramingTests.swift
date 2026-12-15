import XCTest
@testable import InkCore

final class ContentFramingTests: XCTestCase {
  func stroke(_ points: [(Float, Float)], r: Float = 1) -> Stroke {
    Stroke(id: StrokeID(1), color: InkColor(hex: 0xFFFFFF), nodes: points.map { StrokeNode(x: $0.0, y: $0.1, r: r) })
  }

  let layout = NotebookLayout(pages: [Page(size: Vec2(3000, 4000), paper: PageTemplate.gridDark.paper(pageWidth: 612))])
  func limits(_ viewport: Vec2 = Vec2(1000, 800)) -> CameraLimits { CameraLimits(layout: layout, viewport: viewport) }

  func testBoundsHoldEveryStrokeWithItsRadiusAndEveryPicture() {
    let box = ContentFraming.contentBounds(strokes: [stroke([(10, 20), (30, 40)], r: 2), stroke([(100, 5)], r: 1)], images: [])
    XCTAssertEqual(box, Rect(x: 8, y: 4, width: 93, height: 38))
  }

  func testAnEmptyPageHasNoBounds() {
    XCTAssertNil(ContentFraming.contentBounds(strokes: [], images: []))
  }

  func testAPictureCountsToo() {
    let image = ImageItem(id: ImageID(1), asset: AssetHash.id(of: Data([1])), pixelWidth: 100, pixelHeight: 50, center: Vec2(500, 600), width: 200)
    let box = ContentFraming.contentBounds(strokes: [], images: [image])!
    XCTAssertEqual(box.minX, 400, accuracy: 1e-9)
    XCTAssertEqual(box.maxY, 650, accuracy: 1e-9)
  }

  func testBigContentIsFramedWithAMarginAndCentred() {
    let l = limits()
    let current = Camera(centre: Vec2(1500, 400), zoom: l.fitZoom, viewport: Vec2(1000, 800))
    let rect = Rect(x: 500, y: 1000, width: 2000, height: 1500)
    let camera = ContentFraming.camera(framing: rect, current: current, limits: l)
    XCTAssertEqual(camera.centre.x, rect.mid.x, accuracy: 1e-6)
    XCTAssertEqual(camera.centre.y, rect.mid.y, accuracy: 1e-6)
    // the content fits the viewport with the margin
    let tl = camera.viewPoint(fromNotebook: rect.origin), br = camera.viewPoint(fromNotebook: Vec2(rect.maxX, rect.maxY))
    XCTAssertGreaterThanOrEqual(tl.x, ContentFraming.margin - 1e-6)
    XCTAssertLessThanOrEqual(br.x, 1000 - ContentFraming.margin + 1e-6)
    XCTAssertGreaterThanOrEqual(tl.y, ContentFraming.margin - 1e-6)
    XCTAssertLessThanOrEqual(br.y, 800 - ContentFraming.margin + 1e-6)
  }

  func testSmallContentIsNotZoomedInPastLifeSizeAndIsCentred() {
    let l = limits()
    let current = Camera(centre: Vec2(1500, 400), zoom: 0.5, viewport: Vec2(1000, 800))
    let camera = ContentFraming.camera(framing: Rect(x: 1400, y: 1000, width: 40, height: 20), current: current, limits: l)
    XCTAssertEqual(camera.zoom, 1.0, accuracy: 1e-9)
    XCTAssertEqual(camera.centre.x, 1420, accuracy: 1e-6)
  }

  func testTheZoomNeverPassesTheLimits() {
    let l = limits()
    let current = Camera(centre: Vec2(1500, 400), zoom: l.maxZoom, viewport: Vec2(1000, 800))
    let camera = ContentFraming.camera(framing: Rect(x: 0, y: 0, width: 100000, height: 100000), current: current, limits: l)
    XCTAssertEqual(camera.zoom, l.clampZoom(camera.zoom))
    XCTAssertGreaterThanOrEqual(camera.zoom, l.minZoom)
  }
}
