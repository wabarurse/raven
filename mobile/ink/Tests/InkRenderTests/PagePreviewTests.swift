import XCTest
import Metal
import ImageIO
@testable import InkCore
@testable import InkRender

/// The library's covers and the page overview's thumbnails: a page of a saved notebook, drawn by the engine's own renderer.
final class PagePreviewTests: XCTestCase {
  var directory: URL!

  override func setUpWithError() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device on this machine") }
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-preview-\(UUID().uuidString).inkbook")
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

  func decode(_ png: Data) throws -> (width: Int, height: Int, pixel: (Int, Int) -> (r: Int, g: Int, b: Int)) {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = try XCTUnwrap(CGContext(
      data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return (width, height, { x, y in let i = (y * width + x) * 4; return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2])) })
  }

  func makeNotebook(first: PageTemplate, withInk: Bool) throws {
    let pages = [Page(background: .template(first)), Page(background: .template(.blankLight))]
    let opened = try NotebookStorage.open(at: directory, makePages: { pages })
    if withInk {
      let store = StrokeStore()
      let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFF0000), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 400), radius: 6), to: StrokeNode(Vec2(500, 400), radius: 6)))
      try opened.storage.write(pages: pages, strokes: [pages[0].id: [stroke]])
    }
  }

  func testTheCoverIsThePageOnItsOwnPaperWithItsInkAndNoBorder() throws {
    try makeNotebook(first: .blankDark, withInk: true)
    let png = try XCTUnwrap(try PagePreviewRenderer().previewPNG(notebook: directory, pageIndex: 0, width: 306))
    let image = try decode(png)
    XCTAssertEqual(image.width, 306)
    XCTAssertEqual(image.height, 396, "a Letter page's proportions")
    let dark = PagePalette.ravenh.darkFill
    func close(_ p: (r: Int, g: Int, b: Int), _ r: Double, _ g: Double, _ b: Double) -> Bool {
      abs(Double(p.r) - r * 255) < 3 && abs(Double(p.g) - g * 255) < 3 && abs(Double(p.b) - b * 255) < 3
    }
    // The paper colour right up to the very edge: no outline, no shadow, no margin.
    for (x, y) in [(0, 0), (305, 0), (0, 395), (305, 395), (150, 5), (3, 200)] {
      XCTAssertTrue(close(image.pixel(x, y), dark.r, dark.g, dark.b), "the corner/edge pixel (\(x), \(y)) is the paper: \(image.pixel(x, y))")
    }
    let ink = image.pixel(153, 200)   // the middle of the line (page unit 300, 400 at half scale)
    XCTAssertGreaterThan(ink.r, 200)
    XCTAssertLessThan(ink.g, 60, "the stroke is red")
  }

  func testALightFirstPageGivesAWhiteCoverAndASecondPageCanBeAskedFor() throws {
    try makeNotebook(first: .blankDark, withInk: false)
    let renderer = try PagePreviewRenderer()
    let opened = try NotebookStorage.open(at: directory, makePages: { [] })
    let second = try decode(try XCTUnwrap(renderer.previewPNG(notebook: directory, pageID: opened.pages[1].id, width: 100)))
    XCTAssertEqual(second.pixel(50, 60).r, 255, "the second page is blank light: white")
    let first = try decode(try XCTUnwrap(renderer.previewPNG(notebook: directory, pageIndex: 0, width: 100)))
    XCTAssertLessThan(first.pixel(50, 60).r, 80, "and the first is dark")
  }

  func testAMissingOrEmptyNotebookGivesNothingNotACrash() throws {
    let renderer = try PagePreviewRenderer()
    XCTAssertNil(renderer.previewPNG(notebook: directory.appendingPathComponent("nope"), pageIndex: 0, width: 100))
    try makeNotebook(first: .gridDark, withInk: false)
    XCTAssertNil(renderer.previewPNG(notebook: directory, pageIndex: 9, width: 100))
  }
}
