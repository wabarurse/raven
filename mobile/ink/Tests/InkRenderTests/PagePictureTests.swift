import XCTest
import Metal
import ImageIO
import CoreGraphics
import CoreText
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
      (Vec2(612, 792), 1200, 1200),     // Letter: the wanted width, 1553 tall
      (Vec2(2000, 500), 1200, 1200),    // wide
      (Vec2(612, 792), 840, 840),       // a narrower retry
      (Vec2(788, 16_000), 1200, 98),    // an imported infinite canvas: the height's limit wins (2000 px tall)
      (Vec2(612, 3200), 1200, 382),     // the tallest image page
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
    XCTAssertEqual(picture.height, 1553)
    XCTAssertTrue(picture.isGray, "no colour on the page: 8-bit grey loses nothing")
    let image = try decode(picture.png)
    XCTAssertEqual(image.width, 1200)
    XCTAssertTrue(image.gray)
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
    XCTAssertEqual(picture.height, 2000, accuracy: 12, "as tall as the limit allows")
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
    XCTAssertLessThanOrEqual(picture.png.count, PictureLimits.maxBytes, "under the 700 KB the reader's requests can carry")
    XCTAssertNotNil(picture.colours, "fewer colours came first")
    XCTAssertGreaterThanOrEqual(picture.width, PictureLimits.readableWidth - 100, "and only then fewer pixels, and not many fewer")
    print("PICTURE-MEASURE noise scan: \(picture.png.count) bytes, \(picture.width)x\(picture.height), \(picture.colours.map { "\($0) colours" } ?? "all colours")")
  }

  func testTheLimitIsTheOneTheReaderAsked() {
    XCTAssertEqual(PictureLimits.maxBytes, 700_000)
    XCTAssertLessThan(PictureLimits.maxBytes * 4 / 3, 1_000_000, "about 1 MB as base64")
    XCTAssertLessThan(PictureLimits.maxBytes, PictureLimits.serverMaxBytes, "the server's 3 MB stays the hard limit")
  }

  // MARK: Fewer colours

  func testTheQuantizerKeepsFlatColoursExactAndNeverUsesMoreColoursThanAsked() {
    // 100 x 100: dark paper (43, 43, 43), a red bar, a blue bar and a soft ramp between the paper and white.
    var bytes = [UInt8](repeating: 255, count: 100 * 100 * 4)
    func set(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) { let i = (y * 100 + x) * 4; bytes[i] = b; bytes[i + 1] = g; bytes[i + 2] = r }
    for y in 0..<100 { for x in 0..<100 {
      switch y {
      case 10..<20: set(x, y, 224, 32, 32)
      case 30..<40: set(x, y, 32, 64, 224)
      case 60..<100: let v = UInt8(43 + (x * 212) / 99); set(x, y, v, v, v)
      default: set(x, y, 43, 43, 43)
      }
    } }
    for colours in [256, 16] {
      let q = PictureQuantizer.quantize(bgra: bytes, colours: colours)
      XCTAssertLessThanOrEqual(q.count, colours)
      func colour(_ x: Int, _ y: Int) -> [Int] { let i = Int(q.indices[y * 100 + x]) * 3; return [Int(q.palette[i]), Int(q.palette[i + 1]), Int(q.palette[i + 2])] }
      XCTAssertEqual(colour(50, 5), [43, 43, 43], "the paper is exact with \(colours) colours")
      XCTAssertEqual(colour(50, 15), [224, 32, 32], "a flat ink colour is exact with \(colours) colours")
      XCTAssertEqual(colour(50, 35), [32, 64, 224])
    }
    XCTAssertLessThanOrEqual(PictureQuantizer.quantize(bgra: bytes, colours: 4).count, 4)
    let ramp = PictureQuantizer.quantize(bgra: bytes, colours: 16)
    var worst = 0
    for i in 0..<(100 * 100) {
      let e = Int(ramp.indices[i]) * 3
      worst = max(worst, abs(Int(ramp.palette[e]) - Int(bytes[i * 4 + 2])))
    }
    XCTAssertLessThanOrEqual(worst, 24, "a ramp cut to 16 colours is off by a few levels, not more")
  }

  func testAPalettePictureIsARealPNGOfTheSamePage() throws {
    let page = Page(background: .template(.blankLight))
    let store = StrokeStore()
    let red = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xE02020), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 400), radius: 5), to: StrokeNode(Vec2(500, 400), radius: 5)))
    try write([page], [page.id: .init(strokes: [red])])
    let opened = try XCTUnwrap(PagePreviewRenderer().openPage(notebook: directory, pageID: page.id))
    let image = try XCTUnwrap(PagePreviewRenderer().previewImage(page: opened.page, storage: opened.storage, assets: opened.assets, width: 600))
    let full = try XCTUnwrap(PictureEncoder.encode(image))
    let cut = try XCTUnwrap(PictureEncoder.encode(image, colours: 16))
    XCTAssertEqual(cut.colours, 16)
    XCTAssertLessThan(cut.png.count, full.png.count)
    let a = try decode(full.png), b = try decode(cut.png)
    XCTAssertEqual(a.width, b.width)
    for (x, y) in [(5, 5), (300, 400 * 600 / 612), (150, 200)] {
      let p = a.pixel(x, y), q = b.pixel(x, y)
      XCTAssertLessThanOrEqual(abs(p.r - q.r) + abs(p.g - q.g) + abs(p.b - q.b), 24, "pixel (\(x), \(y)): \(p) and \(q)")
    }
  }

  func testADenseColourPageIsCutToTheLimitAndStaysAColourPage() throws {
    let page = Page(background: .template(.gridDark))
    try write([page], [page.id: .init(strokes: strokes(page, count: 3000))])
    let picture = try XCTUnwrap(renderer.picture(notebook: directory, pageID: page.id))
    XCTAssertLessThanOrEqual(picture.png.count, PictureLimits.maxBytes)
    XCTAssertEqual(picture.width, 1200, "colours went first; the pixels stayed")
    XCTAssertFalse(picture.isGray)
    XCTAssertNotNil(picture.colours)
    let image = try decode(picture.png)
    XCTAssertEqual(image.width, 1200)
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
    let typical = Page(background: .template(.blankLight))
    let typicalStrokes = strokes(typical, count: 300, colour: InkColor(hex: 0x1A1A1A))
    let denseStrokes = strokes(dense, count: 3000)
    XCTAssertEqual(denseStrokes.count, 3000)
    // A scanned page of printed text: off-white paper, 70 lines of 28 pt serif text, scanner grain over it, and one red stroke of ink on top.
    let w = 1700, h = 2200
    var noise = SplitMix64(seed: 5)
    let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.setFillColor(gray: 0.96, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    context.setFillColor(gray: 0.12, alpha: 1)
    let words = "the heat equation separates into a space part and a time part each mode decays at its own rate so the high frequencies die first and the solution smooths out while the boundary conditions fix which modes are allowed".split(separator: " ")
    for line in 0..<62 {
      var text = ""
      var k = line * 7
      while text.count < 64 { text += words[k % words.count] + " "; k += 1 }
      let attributed = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Times New Roman" as CFString, 30, nil), .foregroundColor: CGColor(gray: 0.12, alpha: 1)])
      context.textPosition = CGPoint(x: 150, y: CGFloat(h - 150 - line * 33))
      CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
    }
    let buffer = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<h { for x in 0..<w { let i = y * context.bytesPerRow + x; buffer[i] = UInt8(max(0, min(255, Double(buffer[i]) + (noise.unit() - 0.5) * 16))) } }
    let scan = try ScanImageEncoder.encode(try XCTUnwrap(context.makeImage()))
    let prepared = try PDFImporter.prepare(try ScanPDFBuilder.makePDF([scan]))
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("assets"), withIntermediateDirectories: true)
    let asset = try DirectoryAssetStore(notebook: directory).put(prepared.data)
    let scanned = Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: asset, index: 0)))
    let store = StrokeStore()
    let mark = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xD02020), nodes: StrokeChain.line(from: StrokeNode(Vec2(120, 200), radius: 3), to: StrokeNode(Vec2(480, 260), radius: 3)))
    // The same scan with black ink on it: a gray page (grain and all).
    let scannedGray = Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: asset, index: 0)))
    let blackMark = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x101010), nodes: StrokeChain.line(from: StrokeNode(Vec2(120, 200), radius: 3), to: StrokeNode(Vec2(480, 260), radius: 3)))
    try write([empty, typical, dense, scanned, scannedGray], [typical.id: .init(strokes: typicalStrokes), dense.id: .init(strokes: denseStrokes), scanned.id: .init(strokes: [mark]), scannedGray.id: .init(strokes: [blackMark])])

    _ = renderer.picture(notebook: directory, pageID: empty.id)   // the first draw compiles what it needs
    for (name, page) in [("empty", empty), ("typical-300-strokes-black-on-white", typical), ("dense-3000-strokes", dense), ("scanned-pdf-red-ink", scanned), ("scanned-pdf-black-ink", scannedGray)] {
      var times: [Double] = []
      var picture: PagePicture?
      for _ in 0..<5 {
        let start = CFAbsoluteTimeGetCurrent()
        picture = renderer.picture(notebook: directory, pageID: page.id)
        times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
      }
      let p = try XCTUnwrap(picture)
      times.sort()
      print("PICTURE-MEASURE \(name): \(String(format: "%.0f", times[2])) ms (median of 5, draw + encode), \(p.png.count) bytes, \(p.width)x\(p.height), \(p.isGray ? "gray" : "colour")\(p.colours.map { ", cut to \($0) colours" } ?? "")")
      XCTAssertLessThanOrEqual(p.png.count, PictureLimits.maxBytes)
      save(p, name)
    }
  }

  /// What the owner feels: the frames of a page on screen while a picture is being drawn in the background over and over (the worst case: the app draws one
  /// and then waits a second). A frame here is the engine's own render of a dense page at screen size, waited for. The Mac's GPU is far faster than an iPad's, so
  /// the figures are for the ratio; the bar is loose.
  func testAFrameOnScreenIsBarelyBotheredByAPictureBeingDrawn() throws {
    let page = Page(background: .template(.gridDark))
    try write([page], [page.id: .init(strokes: strokes(page, count: 3000))])
    let context = try MetalContext()
    let queue = DispatchQueue(label: "frame.apply")
    let store = StrokeStore(applyQueue: queue), images = ImageStore(applyQueue: queue)
    let opened = try NotebookStorage.open(at: directory, makePages: { [] })
    store.attach(source: opened.storage); images.attach(source: opened.storage)
    store.ensureLoaded(page.id); images.ensureLoaded(page.id)
    let assets = DirectoryAssetStore(notebook: directory)
    let live = try NotebookRenderer.contentRenderer(context: context, content: NotebookContent(strokes: store, images: images), pixels: AssetPixelSource(assets: assets), pdf: CGPDFPageRasterizer(assets: assets), synchronousImages: true, synchronousPDF: true)
    let scene = NotebookScene(pages: [page], layout: NotebookLayout(pages: [page]))
    let region = Rect(origin: .zero, size: page.size)
    func frame() -> Double {
      let start = CFAbsoluteTimeGetCurrent()
      _ = live.renderRegion(scene: scene, page: page.id, rect: region, pixelsPerUnit: 1.5)   // 918 x 1188 px
      return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }
    func measure(_ n: Int) -> (p50: Double, p95: Double, max: Double) {
      var t = (0..<n).map { _ in frame() }
      t.sort()
      return (t[n / 2], t[Int(Double(n) * 0.95)], t[n - 1])
    }
    for _ in 0..<10 { _ = frame() }
    let idle = measure(120)

    let stop = NSLock()
    var stopped = false
    let drawer = Thread { [renderer = renderer!, directory = directory!] in
      while true {
        stop.lock(); let done = stopped; stop.unlock()
        if done { return }
        _ = renderer.picture(notebook: directory, pageID: page.id)
      }
    }
    drawer.qualityOfService = .background
    drawer.start()
    let busy = measure(120)
    stop.lock(); stopped = true; stop.unlock()
    print(String(format: "PICTURE-MEASURE frame (dense page, 918x1188): idle p50 %.1f p95 %.1f max %.1f ms; while pictures are drawn back to back p50 %.1f p95 %.1f max %.1f ms", idle.p50, idle.p95, idle.max, busy.p50, busy.p95, busy.max))
    XCTAssertLessThan(busy.p95, 33, "no frame of the page on screen takes two 60 Hz frames while a picture is drawn")
  }
}
