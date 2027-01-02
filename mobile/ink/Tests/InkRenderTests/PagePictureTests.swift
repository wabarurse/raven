import XCTest
import Metal
import ImageIO
import CoreGraphics
@testable import InkCore
@testable import InkRender

/// The page pictures sent to the server: the engine's own drawing of a page at about 1200 px wide, inside the server's limits (3 MB, 2000 px a side),
/// grey when the page has no colour in it and colour when it has. `RAVEN_PICTURE_SAMPLES=<dir>` saves what it draws there (and the measures print as `PICTURE-MEASURE`).
final class PagePictureTests: XCTestCase {
  var directory: URL!
  var renderer: PagePictureRenderer!

  override func setUpWithError() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device on this machine") }
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-picture-\(UUID().uuidString).inkbook")
    renderer = PagePictureRenderer(renderer: try PagePreviewRenderer())
  }

  override func tearDownWithError() throws { if let directory { try? FileManager.default.removeItem(at: directory) } }

  func decode(_ png: Data) throws -> (width: Int, height: Int, gray: Bool, pixel: (Int, Int) -> (r: Int, g: Int, b: Int)) {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = try XCTUnwrap(CGContext(
      data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return (width, height, image.colorSpace?.model == .monochrome, { x, y in let i = (y * width + x) * 4; return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2])) })
  }

  func save(_ picture: PagePicture, _ name: String) {
    guard let dir = ProcessInfo.processInfo.environment["RAVEN_PICTURE_SAMPLES"] else { return }
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try? picture.png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
  }

  func write(_ pages: [Page], _ content: [PageID: NotebookStorage.PageSnapshot] = [:]) throws {
    let opened = try NotebookStorage.open(at: directory, makePages: { pages })
    if !content.isEmpty { try opened.storage.write(pages: pages, content: content) }
  }

  func strokes(_ page: Page, count: Int, colour: InkColor? = nil) -> [Stroke] {
    let store = StrokeStore()
    SampleContent.fillWithHandwriting(page: page, count: count, seed: 7, store: store)
    var list = store.strokes(on: page.id)?.strokes ?? []
    if let colour { list = list.map { var s = $0; s.color = colour; return s } }
    return list
  }

  // MARK: Fitting to the limits

  func testPixelWidths() {
    let table: [(size: Vec2, wanted: Int, width: Int)] = [
      (Vec2(612, 792), 1200, 1200),     // Letter: the wanted width, 1552 tall
      (Vec2(2000, 500), 1200, 1200),    // wide
      (Vec2(612, 792), 840, 840),       // a narrower retry
      (Vec2(788, 16_000), 1200, 98),    // an imported infinite canvas: the height's limit wins (2000 px tall)
      (Vec2(612, 3200), 1200, 375),     // the tallest image page
    ]
    for row in table {
      let width = PictureLimits.pixelWidth(pageSize: row.size, wanted: row.wanted)
      XCTAssertEqual(width, row.width, "\(row.size) at \(row.wanted)")
      XCTAssertLessThanOrEqual(Int((Double(width) * row.size.y / row.size.x).rounded()), PictureLimits.maxSide, "\(row.size) stays inside the limit")
    }
  }

  // MARK: What is drawn

  func testAnEmptyDarkPageIsAGrayPictureOfTheRightSize() throws {
    let page = Page(background: .template(.gridDark))
    try write([page])
    let picture = try XCTUnwrap(renderer.picture(notebook: directory, pageID: page.id))
    XCTAssertEqual(picture.width, 1200)
    XCTAssertEqual(picture.height, 1552)
    XCTAssertTrue(picture.isGray, "no colour on the page: 8-bit grey loses nothing")
    let image = try decode(picture.png)
    XCTAssertEqual(image.width, 1200)
    XCTAssertTrue(image.gray)
    XCTAssertEqual(image.pixel(3, 3).r, image.pixel(1196, 1540).r, "the paper to the edge")
    XCTAssertLessThan(image.pixel(3, 3).r, 80, "dark paper")
    save(picture, "empty-dark")
  }

  func testAPageWithColourKeepsItsColours() throws {
    let page = Page(background: .template(.blankLight))
    let store = StrokeStore()
    let red = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xE02020), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 400), radius: 5), to: StrokeNode(Vec2(500, 400), radius: 5)))
    let black = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x101010), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 500), radius: 5), to: StrokeNode(Vec2(500, 500), radius: 5)))
    try write([page], [page.id: .init(strokes: [red, black])])
    let picture = try XCTUnwrap(renderer.picture(notebook: directory, pageID: page.id))
    XCTAssertFalse(picture.isGray)
    let image = try decode(picture.png)
    let scale = 1200.0 / 612
    let line = image.pixel(Int(300 * scale), Int(400 * scale))
    XCTAssertGreaterThan(line.r, 190); XCTAssertLessThan(line.g, 70); XCTAssertLessThan(line.b, 70)
    let dark = image.pixel(Int(300 * scale), Int(500 * scale))
    XCTAssertLessThan(dark.r, 60)
    XCTAssertEqual(image.pixel(10, 10).r, 255, "white paper")
    save(picture, "colour")
  }

  func testAVeryTallPageStaysInsideTheLimit() throws {
    let page = Page(size: Vec2(788, 16_000), background: .template(.blankLight))
    try write([page])
    let picture = try XCTUnwrap(renderer.picture(notebook: directory, pageID: page.id))
    XCTAssertLessThanOrEqual(max(picture.width, picture.height), PictureLimits.maxSide)
    XCTAssertEqual(picture.height, 2000, accuracy: 1)
  }

  func testAPhotographicScanThatIsTooBigIsDrawnNarrowerNotDropped() throws {
    // Grain in every pixel: a PNG of it does not compress, so 1200 px wide is over 3 MB.
    var noise = SplitMix64(seed: 3)
    let w = 1700, h = 2200
    let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let buffer = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    for i in 0..<(context.bytesPerRow * h) { buffer[i] = UInt8(truncatingIfNeeded: noise.next() >> 24) }
    let scan = try ScanImageEncoder.encode(try XCTUnwrap(context.makeImage()), quality: 0.92)
    let prepared = try PDFImporter.prepare(try ScanPDFBuilder.makePDF([scan]))
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("assets"), withIntermediateDirectories: true)
    let asset = try DirectoryAssetStore(notebook: directory).put(prepared.data)
    let page = Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: asset, index: 0)))
    let store = StrokeStore()
    let ink = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFF0000), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 100), radius: 3), to: StrokeNode(Vec2(400, 300), radius: 3)))
    try write([page], [page.id: .init(strokes: [ink])])
    let picture = try XCTUnwrap(renderer.picture(notebook: directory, pageID: page.id))
    XCTAssertLessThanOrEqual(picture.png.count, PictureLimits.maxBytes)
    XCTAssertLessThan(picture.width, 1200, "it took a narrower drawing to fit")
    XCTAssertGreaterThanOrEqual(picture.width, 480)
  }

  func testAPageTheNotebookDoesNotHaveGivesNothing() throws {
    let page = Page(background: .template(.blankLight))
    try write([page])
    XCTAssertNil(renderer.picture(notebook: directory, pageID: PageID(UUID())))
    XCTAssertNil(renderer.picture(notebook: directory.appendingPathComponent("nope"), pageID: page.id))
  }

  // MARK: Figures

  /// Time and bytes for the three kinds of page the owner asked about. Budgets are loose (the Mac's GPU); the figures are for the PR.
  func testMeasuresOfAnEmptyADenseAndAScannedPage() throws {
    let empty = Page(background: .template(.gridDark))
    let dense = Page(background: .template(.gridDark))
    let denseStrokes = strokes(dense, count: 3000)
    XCTAssertEqual(denseStrokes.count, 3000)
    // A scanned text page: white, grain, lines of dark "text", and one red stroke over it.
    let w = 1700, h = 2200
    var noise = SplitMix64(seed: 5)
    let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    let buffer = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
      for x in 0..<w {
        let inText = (y % 44) < 18 && x > 150 && x < 1550 && (x / 9 + y / 44) % 7 != 0
        let base: Double = inText ? 40 : 244
        buffer[y * context.bytesPerRow + x] = UInt8(max(0, min(255, base + (noise.unit() - 0.5) * 14)))
      }
    }
    let scan = try ScanImageEncoder.encode(try XCTUnwrap(context.makeImage()))
    let prepared = try PDFImporter.prepare(try ScanPDFBuilder.makePDF([scan]))
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("assets"), withIntermediateDirectories: true)
    let asset = try DirectoryAssetStore(notebook: directory).put(prepared.data)
    let scanned = Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: asset, index: 0)))
    let store = StrokeStore()
    let mark = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xD02020), nodes: StrokeChain.line(from: StrokeNode(Vec2(120, 200), radius: 3), to: StrokeNode(Vec2(480, 260), radius: 3)))
    try write([empty, dense, scanned], [dense.id: .init(strokes: denseStrokes), scanned.id: .init(strokes: [mark])])

    _ = renderer.picture(notebook: directory, pageID: empty.id)   // the first draw compiles what it needs
    for (name, page) in [("empty", empty), ("dense-3000-strokes", dense), ("scanned-pdf", scanned)] {
      var times: [Double] = []
      var picture: PagePicture?
      for _ in 0..<5 {
        let start = CFAbsoluteTimeGetCurrent()
        picture = renderer.picture(notebook: directory, pageID: page.id)
        times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
      }
      let p = try XCTUnwrap(picture)
      times.sort()
      print("PICTURE-MEASURE \(name): \(String(format: "%.0f", times[2])) ms (median of 5, draw + encode), \(p.png.count) bytes, \(p.width)x\(p.height), \(p.isGray ? "gray" : "colour")")
      XCTAssertLessThanOrEqual(p.png.count, PictureLimits.maxBytes)
      save(p, name)
    }
  }
}
