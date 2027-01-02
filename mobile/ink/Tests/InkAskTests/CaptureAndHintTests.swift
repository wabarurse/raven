import XCTest
import InkCore
@testable import InkAsk

/// The mappings between the page, the picture, the glass and the hint: the arithmetic that zoom, a turned device, a page that grew and other page sizes
/// could get wrong. Pure, so each case is a line of a table.
final class CaptureAndHintTests: XCTestCase {
  func testThePictureOfAnArea() {
    let letter = Vec2(612, 792)
    let cases: [(name: String, area: Rect, page: Vec2, rect: Rect?, longSide: Int?)] = [
      ("inside", Rect(x: 100, y: 200, width: 200, height: 100), letter, Rect(x: 100, y: 200, width: 200, height: 100), 600),
      ("hangs over the edge: only paper that exists", Rect(x: 500, y: 700, width: 300, height: 300), letter, Rect(x: 500, y: 700, width: 112, height: 92), 336),
      ("starts before the page", Rect(x: -50, y: -20, width: 150, height: 90), letter, Rect(x: 0, y: 0, width: 100, height: 70), 300),
      ("off the page", Rect(x: 700, y: 900, width: 50, height: 50), letter, nil, nil),
      ("page grown since the lasso: the same area, now whole", Rect(x: 500, y: 700, width: 300, height: 300), Vec2(900, 1200), Rect(x: 500, y: 700, width: 300, height: 300), 900),
      ("A4", Rect(x: 0, y: 0, width: 595, height: 842), Vec2(595, 842), Rect(x: 0, y: 0, width: 595, height: 842), 2000),
      ("a huge area is capped at 2000 px", Rect(x: 0, y: 0, width: 3000, height: 1000), Vec2(3000, 20000), Rect(x: 0, y: 0, width: 3000, height: 1000), 2000),
      ("a tiny lasso still gets something legible", Rect(x: 10, y: 10, width: 6, height: 4), letter, Rect(x: 10, y: 10, width: 6, height: 4), 96),
      ("a page of no size", Rect(x: 0, y: 0, width: 10, height: 10), Vec2(0, 0), nil, nil),
    ]
    for item in cases {
      let plan = SelectionPicturePlan(area: item.area, pageSize: item.page)
      XCTAssertEqual(plan?.rect, item.rect, item.name)
      XCTAssertEqual(plan?.firstLongSide, item.longSide, item.name)
    }
  }

  func testThePictureSaysItsRealScale() throws {
    let plan = try XCTUnwrap(SelectionPicturePlan(area: Rect(x: 10, y: 20, width: 400, height: 100), pageSize: Vec2(612, 792)))
    let selection = plan.wireSelection(pixelWidth: 800)
    XCTAssertEqual(selection.pixelsPerUnit, 2, accuracy: 1e-9, "a picture scaled down to fit says so")
    XCTAssertEqual([selection.x, selection.y, selection.w, selection.h], [10, 20, 400, 100])
    XCTAssertEqual(plan.pixelsPerUnit(longSide: 1200), 3, accuracy: 1e-9)
  }

  func testWhereTheHintPoints() {
    // A camera on page 1 (Letter, 612 wide, at notebook y 20...812) and another page below it (y 830...1622).
    func camera(centre: Vec2, zoom: Double, viewport: Vec2) -> Camera { Camera(centre: centre, zoom: zoom, viewport: viewport) }
    let portrait = camera(centre: Vec2(306, 416), zoom: 1, viewport: Vec2(612, 800))
    let landscape = camera(centre: Vec2(306, 416), zoom: 1, viewport: Vec2(1100, 612))
    let zoomedIn = camera(centre: Vec2(306, 416), zoom: 4, viewport: Vec2(612, 800))
    let onPage2 = Rect(x: 100, y: 900, width: 200, height: 100)
    let nearMiddle = Rect(x: 280, y: 400, width: 40, height: 30)
    let cases: [(name: String, drawing: Rect?, camera: Camera, direction: OffViewHint.Direction?)] = [
      ("in view", nearMiddle, portrait, nil),
      ("nothing drawn", nil, portrait, nil),
      ("the next page, below", onPage2, portrait, .below),
      ("a turned device sees less height", onPage2, landscape, .below),
      ("above", Rect(x: 100, y: -300, width: 50, height: 50), portrait, .above),
      ("zoomed in: a corner of the same page is out of view", Rect(x: 20, y: 40, width: 80, height: 40), zoomedIn, .above),
      ("to the left of a zoomed in view", Rect(x: 10, y: 400, width: 30, height: 30), zoomedIn, .left),
      ("to the right", Rect(x: 590, y: 400, width: 20, height: 20), zoomedIn, .right),
    ]
    for item in cases {
      let hint = OffViewHint.evaluate(drawing: item.drawing, pageNumber: 2, camera: item.camera)
      XCTAssertEqual(hint?.direction, item.direction, item.name)
      if let hint, let drawing = item.drawing { XCTAssertEqual(hint.target, drawing.mid, item.name) }
    }
    XCTAssertNil(OffViewHint.evaluate(drawing: onPage2, pageNumber: 2, camera: camera(centre: .zero, zoom: 1, viewport: .zero)), "no view yet")
    let hint = OffViewHint.evaluate(drawing: onPage2, pageNumber: 2, camera: portrait)
    XCTAssertEqual(hint?.camera(from: portrait).zoom, 1, "a tap moves the view, it never changes the zoom")
  }

  func testTheMarkFollowsTheGlass() {
    let outline = [Vec2(10, 10), Vec2(110, 10), Vec2(110, 60)]
    let pageOrigin = Vec2(20, 400)
    let cases: [(zoom: Double, centre: Vec2, viewport: Vec2, first: Vec2)] = [
      (1, Vec2(320, 800), Vec2(600, 800), Vec2(10 + 20 - 320 + 300, 10 + 400 - 800 + 400)),
      (2, Vec2(320, 800), Vec2(600, 800), Vec2((30 - 320) * 2 + 300, (410 - 800) * 2 + 400)),
      (2, Vec2(320, 800), Vec2(800, 600), Vec2((30 - 320) * 2 + 400, (410 - 800) * 2 + 300)),
    ]
    for c in cases {
      let points = AreaMark.viewPolygon(outline: outline, pageOrigin: pageOrigin, camera: Camera(centre: c.centre, zoom: c.zoom, viewport: c.viewport))
      XCTAssertEqual(points.count, 3)
      XCTAssertEqual(points[0].x, c.first.x, accuracy: 1e-9)
      XCTAssertEqual(points[0].y, c.first.y, accuracy: 1e-9)
      XCTAssertEqual((points[1] - points[0]).x, 100 * c.zoom, accuracy: 1e-9, "zoom scales the outline")
    }
  }

  func testInkIsMadeReadableOnItsPaper() {
    let cases: [(name: String, hex: UInt32, dark: Bool, changes: Bool)] = [
      ("red reads on both", 0xFF0000, false, false), ("red on dark", 0xFF0000, true, false), ("the draft's own blue on light", 0x1F5FD0, false, false), ("its light blue on dark", 0x6CB4FF, true, false),
      ("a dark blue on dark paper", 0x1F3A93, true, true), ("yellow on light paper", 0xFFD60A, false, true), ("white on light", 0xFFFFFF, false, true), ("black on dark", 0x000000, true, true),
      ("dark green on dark", 0x0B3D0B, true, true), ("pale pink on light", 0xFFC0CB, false, true),
    ]
    for item in cases {
      let out = Legibility.adjust(item.hex, darkPaper: item.dark)
      XCTAssertEqual(out != item.hex, item.changes, item.name)
      if item.dark { XCTAssertGreaterThanOrEqual(Legibility.luminance(out), Legibility.darkestOnDark - 0.02, item.name) } else { XCTAssertLessThanOrEqual(Legibility.luminance(out), Legibility.brightestOnLight + 0.02, item.name) }
    }
    let blue = Legibility.adjust(0x1F3A93, darkPaper: true)
    XCTAssertGreaterThan(blue & 255, (blue >> 16) & 255, "a blue stays a blue")
  }

  func testWhatIsSaidToTheOwner() {
    XCTAssertEqual(AskProblem(.unreachable).message, "can't reach orca — on tailscale?")
    XCTAssertEqual(AskProblem(.rejected(status: 403, message: "whatever the server said")).message, "not allowed from this device")
    XCTAssertEqual(AskProblem(.rejected(status: 400, message: "")).message, "orca said no (400)")
    XCTAssertEqual(AskProblem(.dropped).message, "the answer stopped early")
    XCTAssertEqual(AskProblem(.rejected(status: 503, message: "20 questions are waiting\nmore lines")).message, "20 questions are waiting")
    XCTAssertLessThanOrEqual(AskProblem.said(String(repeating: "word ", count: 200)).message.count, 140)
  }
}
