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

  /// The library's covers and the page overview draw what the notebook has beyond ink: a picture with ink over it, and a PDF page.
  func testACoverShowsAPictureUnderItsInkAndAPDFPageShowsThePDF() throws {
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("assets"), withIntermediateDirectories: true)
    let assets = DirectoryAssetStore(notebook: directory)
    let picture = try assets.put(TestImageFiles.make(width: 80, height: 80))
    let pdf = try assets.put(Self.greenPDF())
    let pages = [Page(background: .template(.blankDark)), Page(background: .pdf(PDFPageRef(asset: pdf, index: 0)))]
    let opened = try NotebookStorage.open(at: directory, makePages: { pages })
    let store = StrokeStore()
    // A picture 200 units wide centred at (306, 396); a white line across its lower half (the blue and yellow quadrants).
    let image = ImageItem(id: ImageID(1), asset: picture, pixelWidth: 80, pixelHeight: 80, center: Vec2(306, 396), width: 200)
    let ink = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(150, 446), radius: 6), to: StrokeNode(Vec2(462, 446), radius: 6)))
    try opened.storage.write(pages: pages, content: [pages[0].id: .init(strokes: [ink], images: [image])])
    let renderer = try PagePreviewRenderer()

    let cover = try decode(try XCTUnwrap(renderer.previewPNG(notebook: directory, pageIndex: 0, width: 306)))   // half scale
    let red = cover.pixel(153 - 25, 198 - 25), green = cover.pixel(153 + 25, 198 - 25)
    XCTAssertTrue(red.r > 200 && red.g < 60 && red.b < 60, "the picture's red quadrant: \(red)")
    XCTAssertTrue(green.g > 200 && green.r < 60, "and its green one: \(green)")
    let over = cover.pixel(153 - 25, 223)
    XCTAssertTrue(over.r > 220 && over.g > 220 && over.b > 220, "the white line is drawn over the blue quadrant: \(over)")

    let pdfPage = try decode(try XCTUnwrap(renderer.previewPNG(notebook: directory, pageIndex: 1, width: 306)))
    let middle = pdfPage.pixel(153, 198)
    XCTAssertTrue(middle.g > 150 && middle.r < 80 && middle.b < 80, "the PDF's green fill: \(middle)")
  }

  /// A one-page Letter PDF filled green.
  static func greenPDF() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let consumer = CGDataConsumer(data: data as CFMutableData)!
    let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(srgbRed: 0, green: 0.8, blue: 0, alpha: 1))
    context.fill(box)
    context.endPDFPage()
    context.closePDF()
    return data as Data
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
