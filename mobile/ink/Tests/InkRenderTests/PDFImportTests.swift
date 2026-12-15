import XCTest
import CoreGraphics
import Metal
import InkCore
@testable import InkRender

/// PDFs from code, read by CoreGraphics: what import learns (page count, size with the crop box and rotation applied, the refusal of a
/// password-protected file) and what the rasteriser draws (the right colours in the right places, rotation and crop included, a tile's gutter
/// holding its neighbour's pixels, one open document serving several threads).
final class PDFImportTests: XCTestCase {
  func rgb(_ image: DecodedImage, x: Int, y: Int) -> (Int, Int, Int) {
    let o = (y * image.width + x) * 4
    return (Int(image.bgra[o + 2]), Int(image.bgra[o + 1]), Int(image.bgra[o]))
  }

  func assertColour(_ got: (Int, Int, Int), _ want: (r: UInt8, g: UInt8, b: UInt8), _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(got.0, Int(want.r), accuracy: 14, "\(what): red", file: file, line: line)
    XCTAssertEqual(got.1, Int(want.g), accuracy: 14, "\(what): green", file: file, line: line)
    XCTAssertEqual(got.2, Int(want.b), accuracy: 14, "\(what): blue", file: file, line: line)
  }

  func store(_ data: Data) throws -> (CGPDFPageRasterizer, AssetID) {
    let assets = MemoryAssetStore()
    let id = try assets.put(data)
    return (CGPDFPageRasterizer(assets: assets), id)
  }

  /// The page at its own size, one pixel to a unit.
  func whole(_ rasterizer: CGPDFPageRasterizer, _ asset: AssetID, page index: Int, size: Vec2) throws -> DecodedImage {
    try rasterizer.rasterize(PDFRasterJob(page: PDFPageRef(asset: asset, index: index), pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: Int(size.x), pixelHeight: Int(size.y)))
  }

  // MARK: Import

  func testAnImportKnowsEveryPagesSizeWithTheCropBoxAndRotationApplied() throws {
    let imported = try PDFImporter.prepare(GeneratedPDF.sample(pageCount: 4))
    XCTAssertEqual(imported.pages.count, 4)
    XCTAssertEqual(imported.pages[0].size, Vec2(612, 792), "Letter")
    XCTAssertEqual(imported.pages[1].size, Vec2(842, 595), "A4 landscape")
    XCTAssertEqual(imported.pages[2].size, Vec2(792, 612), "Letter with /Rotate 90 is a landscape page")
    XCTAssertEqual(imported.pages[3].size, Vec2(600, 800), "the crop box (50 ... 650 x 50 ... 850) of a 700 x 900 media box")
    XCTAssertEqual(imported.data, GeneratedPDF.sample(pageCount: 4), "the file is kept as it is")
  }

  func testAPDFOfManyPagesIsMeasuredWithoutDrawingAny() throws {
    let started = ProcessInfo.processInfo.systemUptime
    let imported = try PDFImporter.prepare(GeneratedPDF.sample(pageCount: 200))
    XCTAssertEqual(imported.pages.count, 200)
    XCTAssertEqual(imported.pages[199].size, imported.pages[3].size, "the sample repeats every four pages")
    XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 5, "200 pages of boxes are not a render")
  }

  func testAHugePageIsScaledIntoTheUsableRange() throws {
    let data = GeneratedPDF.make([GeneratedPDF.PageSpec.standard(width: 5000, height: 10000)])
    let size = try PDFImporter.prepare(data).pages[0].size
    XCTAssertEqual(size.y, 3200, accuracy: 1e-9)
    XCTAssertEqual(size.x, 1600, accuracy: 1e-9)
  }

  func testASmallPageScaledUpIsFilledByItsPDF() throws {
    // 100 x 100 points becomes a 200 x 200 page: the PDF is drawn twice as large, filling it (CoreGraphics' drawing transform never
    // scales up, which left it at 100 x 100 in the middle of a white page). Also turned a quarter.
    for rotate in [0, 90] {
      let data = GeneratedPDF.make([GeneratedPDF.PageSpec.standard(width: 100, height: 100, rotate: rotate)])
      let size = try PDFImporter.prepare(data).pages[0].size
      XCTAssertEqual(size, Vec2(200, 200))
      let (rasterizer, id) = try store(data)
      let image = try whole(rasterizer, id, page: 0, size: size)
      for (x, y) in [(3, 3), (3, 196), (196, 3), (196, 196), (100, 100)] {
        let c = rgb(image, x: x, y: y)
        XCTAssertFalse(c.0 > 240 && c.1 > 240 && c.2 > 240, "rotate \(rotate): (\(x), \(y)) is the PDF's, not white paper: \(c)")
      }
      if rotate == 0 {
        assertColour(rgb(image, x: 70, y: 70), GeneratedPDF.green, "the 40-point square is 80 units after the scale")
        assertColour(rgb(image, x: 190, y: 190), GeneratedPDF.blue, "the right half reaches the page's corner")
      }
    }
  }

  func testAPasswordProtectedPDFIsRefusedWithAMessage() throws {
    let data = GeneratedPDF.encrypted()
    XCTAssertFalse(data.isEmpty)
    XCTAssertThrowsError(try PDFImporter.prepare(data)) {
      XCTAssertEqual($0 as? PDFFailure, .encrypted)
      XCTAssertTrue("\($0)".contains("password"), "the message says why: \($0)")
    }
  }

  func testBytesThatAreNoPDFAreRefused() {
    XCTAssertThrowsError(try PDFImporter.prepare(Data("hello, not a pdf".utf8))) { XCTAssertEqual($0 as? PDFFailure, .unreadable) }
    XCTAssertThrowsError(try PDFImporter.prepare(Data())) { XCTAssertEqual($0 as? PDFFailure, .unreadable) }
  }

  // MARK: Raster

  func testEachSamplePageIsDrawnWithItsColoursWhereTheyBelong() throws {
    let data = GeneratedPDF.sample(pageCount: 4)
    let (rasterizer, asset) = try store(data)
    let sizes = try PDFImporter.prepare(data).pages.map { $0.size }

    // Page 1, Letter: red left, blue right, the green square at the top-left (the first row of the bitmap is the top).
    var image = try whole(rasterizer, asset, page: 0, size: sizes[0])
    assertColour(rgb(image, x: 100, y: 400), GeneratedPDF.red, "left half")
    assertColour(rgb(image, x: 500, y: 400), GeneratedPDF.blue, "right half")
    assertColour(rgb(image, x: 20, y: 20), GeneratedPDF.green, "the square, top-left")
    assertColour(rgb(image, x: 20, y: 770), GeneratedPDF.red, "bottom-left is not the square: the bitmap is not upside down")
    assertColour(rgb(image, x: 580, y: 20), GeneratedPDF.blue, "top-right is blue")

    // Page 2, A4 landscape.
    image = try whole(rasterizer, asset, page: 1, size: sizes[1])
    assertColour(rgb(image, x: 100, y: 300), GeneratedPDF.red, "A4 left")
    assertColour(rgb(image, x: 700, y: 300), GeneratedPDF.blue, "A4 right")
    assertColour(rgb(image, x: 20, y: 20), GeneratedPDF.green, "A4 square")

    // Page 3, turned a quarter clockwise: the left half is now the top, the square at the top-right.
    image = try whole(rasterizer, asset, page: 2, size: sizes[2])
    assertColour(rgb(image, x: 400, y: 100), GeneratedPDF.red, "turned: red on top")
    assertColour(rgb(image, x: 400, y: 500), GeneratedPDF.blue, "turned: blue below")
    assertColour(rgb(image, x: 770, y: 20), GeneratedPDF.green, "turned: the square moved to the top-right")
    assertColour(rgb(image, x: 20, y: 20), GeneratedPDF.red, "turned: top-left is red")

    // Page 4, cropped: the crop box is the page; the media box's margin is not in it.
    image = try whole(rasterizer, asset, page: 3, size: sizes[3])
    assertColour(rgb(image, x: 100, y: 400), GeneratedPDF.red, "cropped left")
    assertColour(rgb(image, x: 500, y: 400), GeneratedPDF.blue, "cropped right")
    assertColour(rgb(image, x: 20, y: 20), GeneratedPDF.green, "cropped square at the crop box's corner")
  }

  func testAPagePaintedOnNothingIsOpaqueWhite() throws {
    let data = GeneratedPDF.make([GeneratedPDF.PageSpec(width: 200, height: 200)])
    let (rasterizer, asset) = try store(data)
    let image = try whole(rasterizer, asset, page: 0, size: Vec2(200, 200))
    XCTAssertEqual(rgb(image, x: 100, y: 100).0, 255)
    XCTAssertEqual(image.bgra[3], 255, "opaque")
  }

  func testATileHoldsTheNeighboursPixelsInItsGutter() throws {
    // 512 x 512: red left half, blue right half, the boundary at x = 256 = the edge of level-1 tiles (256 units, 2 pixels a unit).
    let data = GeneratedPDF.make([GeneratedPDF.PageSpec.standard(width: 512, height: 512)])
    let (rasterizer, asset) = try store(data)
    let ref = PDFPageRef(asset: asset, index: 0)
    func raster(_ tile: PDFTileKey) throws -> DecodedImage {
      try rasterizer.rasterize(PDFRasterJob(page: ref, pageSize: Vec2(512, 512), region: tile.rasterRegion, pixelWidth: PDFTileScheme.textureSize, pixelHeight: PDFTileScheme.textureSize))
    }
    let g = PDFTileScheme.gutter, core = PDFTileScheme.tileSize
    let left = try raster(PDFTileKey(level: 1, x: 0, y: 0))
    assertColour(rgb(left, x: g + core - 1, y: 300), GeneratedPDF.red, "left tile, last pixel of its middle")
    assertColour(rgb(left, x: g + core, y: 300), GeneratedPDF.blue, "left tile, first pixel of its right gutter: the right tile's colour")
    assertColour(rgb(left, x: g + core + g - 1, y: 300), GeneratedPDF.blue, "left tile, last pixel")
    let right = try raster(PDFTileKey(level: 1, x: 1, y: 0))
    assertColour(rgb(right, x: g - 1, y: 300), GeneratedPDF.red, "right tile, last pixel of its left gutter: the left tile's colour")
    assertColour(rgb(right, x: g, y: 300), GeneratedPDF.blue, "right tile, first pixel of its middle")
    // The page's own edge: outside it the tile is white (no page there).
    assertColour(rgb(left, x: 0, y: 300), (255, 255, 255), "left of the page edge: white")
  }

  func testATileIsTheSamePictureAsTheWholePageAtTheSamePlace() throws {
    let data = GeneratedPDF.sample(pageCount: 1)
    let (rasterizer, asset) = try store(data)
    let ref = PDFPageRef(asset: asset, index: 0)
    let tile = PDFTileKey(level: 2, x: 1, y: 2)   // core (128, 256) ... (256, 384): inside the red half
    let image = try rasterizer.rasterize(PDFRasterJob(page: ref, pageSize: Vec2(612, 792), region: tile.rasterRegion, pixelWidth: 520, pixelHeight: 520))
    assertColour(rgb(image, x: 260, y: 260), GeneratedPDF.red, "middle of a tile in the left half")
    let boundary = PDFTileKey(level: 2, x: 2, y: 2)   // core x 256 ... 384: the red/blue boundary at 306 is inside
    let b = try rasterizer.rasterize(PDFRasterJob(page: ref, pageSize: Vec2(612, 792), region: boundary.rasterRegion, pixelWidth: 520, pixelHeight: 520))
    // x = 306 is 50 units into the core: texel (306 - 255) * 4 = 204.
    assertColour(rgb(b, x: 200, y: 260), GeneratedPDF.red, "just left of the boundary")
    assertColour(rgb(b, x: 210, y: 260), GeneratedPDF.blue, "just right of it")
  }

  func testOneOpenDocumentServesManyThreads() throws {
    let data = GeneratedPDF.sample(pageCount: 4)
    let (rasterizer, asset) = try store(data)
    let sizes = try PDFImporter.prepare(data).pages.map { $0.size }
    let lock = NSLock()
    var colours: [Int: (Int, Int, Int)] = [:]
    DispatchQueue.concurrentPerform(iterations: 32) { i in
      let page = i % 4
      let image = try? whole(rasterizer, asset, page: page, size: sizes[page])
      if let image {
        lock.lock(); colours[i] = rgb(image, x: 100, y: page == 2 ? 100 : 300); lock.unlock()
      }
    }
    XCTAssertEqual(colours.count, 32, "every raster came back")
    for (_, c) in colours { assertColour(c, GeneratedPDF.red, "every thread saw the same page") }
  }

  func testAMissingPageOrFileIsAnErrorNotACrash() throws {
    let data = GeneratedPDF.sample(pageCount: 2)
    let (rasterizer, asset) = try store(data)
    XCTAssertThrowsError(try rasterizer.rasterize(PDFRasterJob(page: PDFPageRef(asset: asset, index: 9), pageSize: Vec2(612, 792), region: Rect(x: 0, y: 0, width: 10, height: 10), pixelWidth: 10, pixelHeight: 10))) {
      XCTAssertEqual($0 as? PDFFailure, .pageMissing(9))
    }
    let other = AssetID(bytes: [UInt8](repeating: 9, count: 32))!
    XCTAssertThrowsError(try rasterizer.rasterize(PDFRasterJob(page: PDFPageRef(asset: other, index: 0), pageSize: Vec2(612, 792), region: Rect(x: 0, y: 0, width: 10, height: 10), pixelWidth: 10, pixelHeight: 10)))
  }

  // MARK: Through the renderer

  func testAGeneratedPDFPageIsDrawnThroughTheWholeStackAtTheFitAndZoomedIn() throws {
    let data = GeneratedPDF.sample(pageCount: 4)
    let (rasterizer, asset) = try store(data)
    let infos = try PDFImporter.prepare(data).pages
    let pages = infos.enumerated().map { Page(size: $1.size, background: .pdf(PDFPageRef(asset: asset, index: $0))) }
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    let context = try MetalContext()
    let content = NotebookContent(strokes: StrokeStore(), images: ImageStore())
    let renderer = try NotebookRenderer.contentRenderer(context: context, content: content, pixels: PatternPixelSource(), pdf: rasterizer, synchronousImages: true, synchronousPDF: true)
    let scene = NotebookScene(pages: pages, layout: NotebookLayout(pages: pages))
    func render(_ rect: Rect, ppu: Double, page: Int) throws -> ImageScene.Picture {
      let pending = renderer.submitRegion(scene: scene, page: pages[page].id, rect: rect, pixelsPerUnit: ppu, showingSelection: false)
      let image = try XCTUnwrap(pending?.finish())
      return ImageScene.Picture(width: image.width, height: image.height, bytes: image.bytes, origin: rect.origin, pixelsPerUnit: ppu)
    }
    func check(_ p: ImageScene.Picture, _ at: Vec2, _ want: (r: UInt8, g: UInt8, b: UInt8), _ what: String) {
      let got = p.rgb(at: at)
      assertColour((Int(got.0), Int(got.1), Int(got.2)), want, what)
    }
    // At 1.5 pixels a unit: the whole-page raster.
    var p = try render(Rect(x: 0, y: 0, width: 612, height: 792), ppu: 1.5, page: 0)
    check(p, Vec2(100, 400), GeneratedPDF.red, "page 1 at the fit: left")
    check(p, Vec2(500, 400), GeneratedPDF.blue, "page 1 at the fit: right")
    check(p, Vec2(20, 20), GeneratedPDF.green, "page 1 at the fit: the square")
    // 12 pixels a unit around the square: tiles of level 4, and the square's edge at 40 units is sharp.
    p = try render(Rect(x: 0, y: 0, width: 60, height: 60), ppu: 12, page: 0)
    check(p, Vec2(30, 30), GeneratedPDF.green, "page 1 zoomed: inside the square")
    check(p, Vec2(45, 30), GeneratedPDF.red, "page 1 zoomed: just outside it")
    check(p, Vec2(30, 45), GeneratedPDF.red, "page 1 zoomed: below it")
    // The turned page, as the owner sees it.
    p = try render(Rect(x: 0, y: 0, width: 792, height: 612), ppu: 1.5, page: 2)
    check(p, Vec2(400, 100), GeneratedPDF.red, "page 3 (turned) at the fit: red above")
    check(p, Vec2(400, 500), GeneratedPDF.blue, "page 3 (turned) at the fit: blue below")
    check(p, Vec2(770, 20), GeneratedPDF.green, "page 3 (turned) at the fit: the square at the top-right")
  }
}
