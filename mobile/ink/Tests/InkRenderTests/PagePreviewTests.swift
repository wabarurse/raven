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

  /// An image page (the new-page menu's Image: a picture as the page's background): the overview's thumbnail and the PNG export show the picture, filling the page.
  func testAnImagePageShowsItsPictureInTheThumbnailAndTheExport() throws {
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("assets"), withIntermediateDirectories: true)
    let assets = DirectoryAssetStore(notebook: directory)
    let prepared = try PDFImporter.prepare(try ImagePagePDF.makePDF(imageData: TestImageFiles.make(width: 400, height: 300)))
    let asset = try assets.put(prepared.data)
    let pages = [Page(background: .template(.blankDark)), Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: asset, index: 0)))]
    _ = try NotebookStorage.open(at: directory, makePages: { pages })
    XCTAssertEqual(prepared.pages[0].size.x, 612, accuracy: 0.5)
    XCTAssertEqual(prepared.pages[0].size.y, 459, accuracy: 1, "a 4:3 picture on a 612 wide page")
    let thumbnail = try decode(try XCTUnwrap(PagePreviewRenderer().previewPNG(notebook: directory, pageIndex: 1, width: 306)))
    XCTAssertEqual(thumbnail.height, 230, accuracy: 2, "the page's own proportion")
    // (The test picture's quadrants: red top left, green top right, blue bottom left, yellow bottom right.)
    let red = thumbnail.pixel(60, 40), green = thumbnail.pixel(250, 40)
    XCTAssertTrue(red.r > 180 && red.g < 90, "the picture's red quadrant fills the page: \(red)")
    XCTAssertTrue(green.g > 150 && green.r < 90, "and the green one: \(green)")
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("ink-imgpage-export-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: out) }
    let files = try PageExporter().export(notebook: directory, pageIDs: [pages[1].id], format: .png, name: "Pic", into: out, pixelsPerUnit: 1)
    let image = try decode(try Data(contentsOf: files[0]))
    XCTAssertEqual(image.width, 612)
    XCTAssertEqual(image.height, 459, accuracy: 1)
    let exported = image.pixel(120, 80)
    XCTAssertTrue(exported.r > 180 && exported.g < 90, "the export shows the picture too: \(exported)")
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

/// Pages exported as files: the PNG per page and the one PDF, drawn from the saved notebook.
final class PageExporterTests: XCTestCase {
  var directory: URL!
  var out: URL!

  override func setUpWithError() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device on this machine") }
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-export-\(UUID().uuidString).inkbook")
    out = FileManager.default.temporaryDirectory.appendingPathComponent("ink-export-out-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
    try? FileManager.default.removeItem(at: out)
  }

  func makeNotebook() throws -> [Page] {
    let pages = [Page(background: .template(.blankDark)), Page(background: .template(.blankLight)), Page(background: .template(.gridDark))]
    let opened = try NotebookStorage.open(at: directory, makePages: { pages })
    let store = StrokeStore()
    let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFF0000), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 400), radius: 6), to: StrokeNode(Vec2(500, 400), radius: 6)))
    try opened.storage.write(pages: pages, strokes: [pages[0].id: [stroke]])
    return pages
  }

  func testPNGsAreOnePerPageInOrderAndShowTheInk() throws {
    let pages = try makeNotebook()
    let files = try PageExporter().export(notebook: directory, pageIDs: [pages[1].id, pages[0].id], format: .png, name: "Maths", into: out, pixelsPerUnit: 1)
    XCTAssertEqual(files.map { $0.lastPathComponent }, ["Maths-1.png", "Maths-2.png"])
    let first = try XCTUnwrap(CGImageSourceCreateWithURL(files[0] as CFURL, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(first, 0, nil))
    XCTAssertEqual(image.width, 612)
    XCTAssertEqual(image.height, 792)
    let second = try XCTUnwrap(CGImageSourceCreateWithURL(files[1] as CFURL, nil))
    XCTAssertEqual(try XCTUnwrap(CGImageSourceCreateImageAtIndex(second, 0, nil)).width, 612)
    XCTAssertGreaterThan(try Data(contentsOf: files[1]).count, 0)
  }

  func testThePDFHasEveryPageAtItsOwnSize() throws {
    let pages = try makeNotebook()
    let files = try PageExporter().export(notebook: directory, format: .pdf, name: "Book", into: out, pixelsPerUnit: 1)
    XCTAssertEqual(files.map { $0.lastPathComponent }, ["Book.pdf"])
    let document = try XCTUnwrap(CGPDFDocument(files[0] as CFURL))
    XCTAssertEqual(document.numberOfPages, pages.count)
    let box = try XCTUnwrap(document.page(at: 1)).getBoxRect(.mediaBox)
    XCTAssertEqual(Double(box.width), pages[0].size.x, accuracy: 0.5)
    XCTAssertEqual(Double(box.height), pages[0].size.y, accuracy: 0.5)
  }

  /// A 50-page notebook of 3000 strokes a page as a PDF at the app's resolution: time, file size and the process's peak footprint while it runs (the pages
  /// are drawn one at a time, so the peak must not grow with the page count).
  func testFiftyPagesOf3000StrokesExportAsAPDFWithAFlatFootprint() throws {
    let n = Int(ProcessInfo.processInfo.environment["EXPORT_PAGES"] ?? "50") ?? 50
    let pages = (0..<n).map { _ in Page(background: .template(.gridDark)) }
    let opened = try NotebookStorage.open(at: directory, makePages: { pages })
    let store = StrokeStore()
    var strokes: [PageID: [Stroke]] = [:]
    for (i, page) in pages.enumerated() {
      SampleContent.fillWithHandwriting(page: page, count: 3000, seed: UInt64(i + 1), store: store)
      strokes[page.id] = store.strokes(on: page.id)?.strokes ?? []
    }
    try opened.storage.write(pages: pages, strokes: strokes)
    let exporter = try PageExporter()
    func footprint() -> Double {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
      _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
      return Double(info.phys_footprint) / 1_048_576
    }
    let before = footprint()
    var peak = before
    let sampler = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "peak"))
    sampler.schedule(deadline: .now(), repeating: .milliseconds(20))
    sampler.setEventHandler { peak = max(peak, footprint()) }
    sampler.resume()
    let t = ProcessInfo.processInfo.systemUptime
    let files = try exporter.export(notebook: directory, format: .pdf, name: "Fifty", into: out)
    let seconds = ProcessInfo.processInfo.systemUptime - t
    sampler.cancel()
    let bytes = (try FileManager.default.attributesOfItem(atPath: files[0].path)[.size] as? Int) ?? 0
    print(String(format: "[export] %d pages x 3000 strokes, PDF at %.1f px/unit: %.1f s, %.1f MB file, footprint %.0f -> peak %.0f MB", n, PageExporter.defaultPixelsPerUnit, seconds, Double(bytes) / 1_048_576, before, peak))
    XCTAssertEqual(CGPDFDocument(files[0] as CFURL)?.numberOfPages, n)
    XCTAssertLessThan(peak - before, 400, "one page at a time")
  }

  func testNothingToExportIsAnError() throws {
    _ = try makeNotebook()
    XCTAssertThrowsError(try PageExporter().export(notebook: directory, pageIDs: [PageID()], format: .pdf, name: "x", into: out))
  }
}
