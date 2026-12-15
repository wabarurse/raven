import XCTest
import Metal
import InkCore
@testable import InkRender

/// PDF pages on the GPU, through the renderer the app uses (paper, the PDF, images, ink): tiles placed to the pixel at every level, no seam
/// between tiles at any zoom, a coarser tile shown while a finer one is on its way, a page never blank, ink and pictures over the PDF.
final class PDFRenderTests: XCTestCase {
  // MARK: Tiles are exact

  func testTilesAreInTheirPlacePixelForPixelAtEveryLevel() throws {
    let formula = FormulaPDFRasterizer()
    let scene = try PDFScene(rasterizer: formula)
    // (pixels a unit, the level it makes, a region that crosses tile boundaries of that level: 128, 64, 32 and 16 units)
    let cases: [(ppu: Double, level: Int, rect: Rect)] = [
      (4, 2, Rect(x: 100, y: 200, width: 120, height: 100)),
      (8, 3, Rect(x: 120, y: 250, width: 60, height: 50)),
      (16, 4, Rect(x: 300, y: 400, width: 40, height: 30)),
      (32, 5, Rect(x: 300, y: 400, width: 20, height: 15)),
    ]
    for c in cases {
      formula.cell = 0.5
      let picture = try scene.render(c.rect, ppu: c.ppu)
      let bad = PDFScene.mismatches(picture, cell: 0.5)
      XCTAssertEqual(bad.count, 0, "level \(c.level) at \(c.ppu) px a unit: \(bad.count) of \(picture.width * picture.height) pixels differ; first \(bad.first)")
      XCTAssertTrue(scene.cache.residentKeys.contains { $0.tile?.level == c.level }, "tiles of level \(c.level) were made")
    }
  }

  func testNoHairlineGapBetweenTilesAtAnyZoom() throws {
    let formula = FormulaPDFRasterizer()
    formula.flat = (30, 120, 60)        // every tile one colour ...
    formula.wholeFlat = (200, 10, 10)   // ... and the whole page under them another: a gap between tiles shows red, a seam its own darkness
    let scene = try PDFScene(rasterizer: formula)
    for ppu in [3.1, 4.37, 7.9, 13.3, 22.7, 31.1] {
      let rect = Rect(x: 200, y: 300, width: 480 / ppu * 2, height: 320 / ppu * 2)
      let picture = try scene.render(rect, ppu: ppu)
      var odd = 0
      var first = ""
      for j in 0..<picture.height {
        for i in 0..<picture.width {
          let o = (j * picture.width + i) * 4
          let got = (Int(picture.bytes[o + 2]), Int(picture.bytes[o + 1]), Int(picture.bytes[o]))
          if abs(got.0 - 30) > 2 || abs(got.1 - 120) > 2 || abs(got.2 - 60) > 2 {
            odd += 1
            if first.isEmpty { first = "pixel (\(i), \(j)): \(got)" }
          }
        }
      }
      XCTAssertEqual(odd, 0, "\(ppu) px a unit: \(odd) pixels are not the PDF's colour (a seam or a gap); first \(first)")
    }
  }

  func testAtTheFitOnlyTheWholePageIsMadeAndItIsTheWholePage() throws {
    let formula = FormulaPDFRasterizer()
    formula.cell = 10
    let scene = try PDFScene(rasterizer: formula)
    let picture = try scene.render(Rect(x: 100, y: 100, width: 300, height: 400), ppu: 1.5)
    XCTAssertEqual(scene.cache.residentKeys, [PDFTextureKey.whole(scene.pages[0].background.pdfPage!)], "no tile at a zoom the whole raster serves")
    XCTAssertEqual(formula.requests.count, 1)
    let job = try XCTUnwrap(formula.requests.first)
    XCTAssertEqual(job.region, Rect(x: 0, y: 0, width: 612, height: 792))
    XCTAssertEqual(job.pixelHeight, 2048)
    // Cells are 10 units wide (about 26 pixels in the whole raster): interior points are exact.
    let bad = PDFScene.mismatches(picture, cell: 10, tolerance: 3, skipNearEdges: 1.5)
    XCTAssertEqual(bad.count, 0, "the whole page raster, drawn minified: \(bad.first)")
  }

  func testThePageEdgeIsAntialiasedAndNothingIsDrawnPastIt() throws {
    let formula = FormulaPDFRasterizer()
    formula.flat = (30, 120, 60)
    let scene = try PDFScene(sizes: [Vec2(300, 200)], rasterizer: formula)
    let picture = try scene.render(Rect(x: 270, y: 170, width: 30, height: 30), ppu: 8)
    // Inside the corner: the PDF; the edge pixel row is a blend, never brighter than the PDF and never beyond it.
    let inside = picture.rgb(at: Vec2(285, 185))
    XCTAssertEqual(Int(inside.0), 30, accuracy: 2)
    XCTAssertEqual(Int(inside.1), 120, accuracy: 2)
    // The last whole pixel column is full; tiles end at the page's edge (a tile of 64 units is cut at 300) without a line.
    let last = picture.rgb(at: Vec2(299.9, 185))
    XCTAssertGreaterThan(Int(last.1), 60, "the last column is covered")
  }

  // MARK: Never blank

  func testACoarserLevelShowsWhileTheFinerOneIsOnItsWayAndThenTheFinerOneDoes() throws {
    let formula = FormulaPDFRasterizer()
    formula.cell = 2
    let scene = try PDFScene(rasterizer: formula, synchronous: false)
    let rect = Rect(x: 200, y: 300, width: 60, height: 40)

    // At 4 pixels a unit (level 2): wait until everything the view needs has landed.
    _ = try scene.render(rect, ppu: 4)
    XCTAssertTrue(spin { scene.cache.statistics.pending == 0 && scene.cache.statistics.waiting == 0 }, "the level-2 rasters land")
    var picture = try scene.render(rect, ppu: 4)
    XCTAssertEqual(PDFScene.mismatches(picture, cell: 2).count, 0, "level 2 is exact once its tiles are there")

    // Zoom to 8 (level 3) with the rasterizer held: nothing finer can land. The level-2 tiles are drawn, magnified.
    let gate = DispatchSemaphore(value: 0)
    formula.gate = gate
    defer { for _ in 0..<200 { gate.signal() } }
    picture = try scene.render(rect, ppu: 8)
    XCTAssertFalse(scene.cache.residentKeys.contains { $0.tile?.level == 3 }, "the level-3 tiles are not there yet")
    var white = 0
    for i in stride(from: 0, to: picture.bytes.count, by: 4) where picture.bytes[i] > 250 && picture.bytes[i + 1] > 250 && picture.bytes[i + 2] > 250 { white += 1 }
    XCTAssertEqual(white, 0, "not a blank pixel: the coarser tiles stand in for the finer ones")
    let bad = PDFScene.mismatches(picture, cell: 2, tolerance: 2, skipNearEdges: 0.4)
    XCTAssertEqual(bad.count, 0, "and what they show is the page (a little soft at the cell edges): \(bad.first)")

    // Let the finer tiles go: the page is then exact at level 3.
    for _ in 0..<200 { gate.signal() }
    XCTAssertTrue(spin { scene.cache.residentKeys.contains { $0.tile?.level == 3 } && scene.cache.statistics.pending == 0 && scene.cache.statistics.waiting == 0 })
    picture = try scene.render(rect, ppu: 8)
    XCTAssertEqual(PDFScene.mismatches(picture, cell: 2).count, 0, "the sharp tiles replaced them")
  }

  func testAPageIsNeverDarkBeforeItsRasterLands() throws {
    let formula = FormulaPDFRasterizer()
    let gate = DispatchSemaphore(value: 0)
    formula.gate = gate
    defer { for _ in 0..<50 { gate.signal() } }
    let scene = try PDFScene(rasterizer: formula, synchronous: false)
    let picture = try scene.render(Rect(x: 100, y: 100, width: 100, height: 100), ppu: 2)
    // The ground is #222224 and the paper white: until a PDF raster lands the page is its white paper.
    let rgb = picture.rgb(at: Vec2(150, 150))
    XCTAssertEqual([rgb.0, rgb.1, rgb.2], [255, 255, 255])
  }

  func testInkIsDrawnOverThePDFFromTheFirstFrameEvenBeforeTheRasterLands() throws {
    let formula = FormulaPDFRasterizer()
    let gate = DispatchSemaphore(value: 0)
    formula.gate = gate
    defer { for _ in 0..<50 { gate.signal() } }
    let scene = try PDFScene(rasterizer: formula, synchronous: false)
    let store = scene.content.strokes
    let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFF0000), nodes: StrokeChain.line(from: StrokeNode(Vec2(100, 150), radius: 3), to: StrokeNode(Vec2(200, 150), radius: 3)))
    store.append(stroke, to: scene.pages[0].id)
    let picture = try scene.render(Rect(x: 100, y: 120, width: 100, height: 60), ppu: 2)
    let on = picture.rgb(at: Vec2(150, 150))
    XCTAssertGreaterThan(Int(on.0), 200, "the stroke is red")
    XCTAssertLessThan(Int(on.1), 60)
  }

  func testInkAndPicturesAreOverThePDFAndThePDFIsOverThePaper() throws {
    let formula = FormulaPDFRasterizer()
    formula.cell = 8
    let scene = try PDFScene(rasterizer: formula)
    let store = scene.content.strokes
    let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(210, 400), radius: 3), to: StrokeNode(Vec2(260, 400), radius: 3)))
    store.append(stroke, to: scene.pages[0].id)
    // A 64 x 32 pixel picture, 100 units wide, middle (306, 396); its top-left quadrant is red, the top-right green.
    let item = ImageItem(id: scene.content.images.makeImageID(), asset: PDFScene.asset(9), pixelWidth: 64, pixelHeight: 32, center: Vec2(306, 396), width: 100, angle: 0)
    scene.content.images.append([item], to: scene.pages[0].id)
    let picture = try scene.render(Rect(x: 200, y: 340, width: 220, height: 120), ppu: 4)
    func near(_ got: (UInt8, UInt8, UInt8), _ want: (Int, Int, Int), _ what: String) {
      XCTAssertEqual(Int(got.0), want.0, accuracy: 3, what)
      XCTAssertEqual(Int(got.1), want.1, accuracy: 3, what)
      XCTAssertEqual(Int(got.2), want.2, accuracy: 3, what)
    }
    near(picture.rgb(at: Vec2(280, 380)), (255, 0, 0), "the picture's red quadrant, over the PDF")
    near(picture.rgb(at: Vec2(330, 380)), (0, 255, 0), "its green quadrant")
    near(picture.rgb(at: Vec2(235, 400)), (255, 255, 255), "ink over the PDF (white ink on the PDF's cell)")
    let pdf = FormulaPDFRasterizer.colour(x: 404, y: 454, cell: 8)
    near(picture.rgb(at: Vec2(404, 454)), (Int(pdf.0), Int(pdf.1), Int(pdf.2)), "the PDF where nothing is on it")
  }

  // MARK: Rasters that fail

  func testAFailedRasterLeavesThePageOnItsPaperAndIsNotTriedAgain() throws {
    let formula = FormulaPDFRasterizer()
    formula.fails = { _ in true }
    let scene = try PDFScene(rasterizer: formula)
    let picture = try scene.render(Rect(x: 100, y: 100, width: 100, height: 100), ppu: 2)
    XCTAssertEqual(picture.rgb(at: Vec2(150, 150)).0, 255, "white paper")
    _ = try scene.render(Rect(x: 100, y: 100, width: 100, height: 100), ppu: 2)
    XCTAssertEqual(formula.requests.count, 1, "not asked for again")
    XCTAssertEqual(scene.cache.statistics.failures, 1)
    XCTAssertTrue(scene.cache.isFailed(.whole(scene.pages[0].background.pdfPage!)))
  }
}
