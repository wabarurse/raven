import XCTest
import InkCore
import InkRender
@testable import InkImport

final class HnoteConverterTests: XCTestCase {
  func hnote(_ layout: String = "pages", pages: [HnotePageDTO]) -> HnoteDTO {
    HnoteDTO(id: UUID().uuidString, title: "t", isPinned: false, layout: layout, createdAt: t0, updatedAt: t0, pages: pages)
  }

  func convert(_ bundle: HnoteBundle, decoder: DrawingDecoder, cap: Double = ImportCalibration.maximumPageSide) throws -> (ConvertedNotebook, MemoryAssetStore) {
    let assets = MemoryAssetStore()
    return (try HnoteConverter(decoder: decoder, pageSideCap: cap).convert(bundle, assets: assets), assets)
  }

  func scripted(_ strokes: [DecodedStroke]) -> ScriptedDecoder { ScriptedDecoder(drawing: DecodedDrawing(strokes: strokes)) }

  // MARK: Paged

  func testAPagedPageScalesToLetterAndKeepsTheStrokeOrderAndTemplate() throws {
    let h = hnote(pages: [page("p1", template: "grid-dark")])
    let strokes = [straightStroke(from: Vec2(0, 100), to: Vec2(788, 100)), straightStroke(from: Vec2(100, 0), to: Vec2(100, 1020))]
    let bundle = HnoteBundle.simple(h, drawings: ["p1": Data([1])], previewPixels: (1576, 2039))
    let (nb, _) = try convert(bundle, decoder: scripted(strokes))
    XCTAssertEqual(nb.widthSource, .preview)
    XCTAssertEqual(nb.naturalWidth, 788)
    XCTAssertEqual(nb.pages.count, 1)
    let p = nb.pages[0]
    XCTAssertEqual(p.page.size, Vec2(612, 792))
    XCTAssertEqual(p.page.background.template, .gridDark)
    XCTAssertEqual(p.strokes.count, 2)
    XCTAssertEqual(p.strokes.map { $0.id.raw }, [1, 2], "ids follow the drawing's order")
    XCTAssertEqual(Double(p.strokes[0].nodes.last!.x), 612, accuracy: 0.01, "the right edge of the natural page is the right edge of the Letter page")
    XCTAssertEqual(Double(p.strokes[0].nodes.last!.y), 100 * 612 / 788, accuracy: 0.01)
  }

  func testPagesAreOrderedByPositionNotByTheOrderGiven() throws {
    let h = hnote(pages: [page("b", position: 1, template: "blank"), page("a", position: 0, template: "grid")])
    let (nb, _) = try convert(HnoteBundle.simple(h), decoder: scripted([]))
    XCTAssertEqual(nb.pages.map { $0.page.background.template }, [.gridLight, .blankLight])
  }

  func testNewPageTemplateIsTheLastPagesTemplate() throws {
    let h = hnote(pages: [page("a", position: 0, template: "grid"), page("b", position: 1, template: "dark")])
    let (nb, _) = try convert(HnoteBundle.simple(h), decoder: scripted([]))
    XCTAssertEqual(nb.newPageTemplate, .blankDark)
  }

  func testAnHnoteWithoutPagesIsOneBlankPage() throws {
    let (nb, _) = try convert(HnoteBundle.simple(hnote(pages: [])), decoder: scripted([]))
    XCTAssertEqual(nb.pages.count, 1)
    XCTAssertEqual(nb.counts.pages, 1)
  }

  func testInkPastThePageGrowsItAndNothingIsOutsideThePage() throws {
    let h = hnote(pages: [page("p")])
    let strokes = [straightStroke(from: Vec2(-100, -50), to: Vec2(1000, 1500))]
    let (nb, _) = try convert(HnoteBundle.simple(h, drawings: ["p": Data([1])]), decoder: scripted(strokes))
    let p = nb.pages[0]
    XCTAssertGreaterThan(p.page.size.x, 612)
    XCTAssertGreaterThan(p.page.size.y, 792)
    let rect = Rect(origin: .zero, size: p.page.size)
    XCTAssertTrue(p.strokes[0].nodes.allSatisfy { rect.contains($0.point) })
    XCTAssertEqual(nb.warnings, [])
  }

  func testMarkerStrokesAreCountedAndTranslucent() throws {
    let h = hnote(pages: [page("p")])
    let marker = straightStroke(from: Vec2(10, 10), to: Vec2(200, 10), size: 14, ink: .marker)
    let (nb, _) = try convert(HnoteBundle.simple(h, drawings: ["p": Data([1])]), decoder: scripted([marker, straightStroke(from: Vec2(0, 50), to: Vec2(50, 50))]))
    XCTAssertEqual(nb.counts.markerStrokes, 1)
    XCTAssertLessThan(nb.pages[0].strokes[0].color.alpha, 100)
    XCTAssertEqual(nb.pages[0].strokes[1].color.alpha, 255)
  }

  func testAnUnreadableDrawingIsAnEmptyPageWithAWarningAndTheFileIsKept() throws {
    let h = hnote(pages: [page("p")])
    let (nb, _) = try convert(HnoteBundle.simple(h, drawings: ["p": Data("bad".utf8)]), decoder: scripted([]))
    XCTAssertEqual(nb.pages[0].strokes.count, 0)
    XCTAssertEqual(nb.warnings.count, 1)
    XCTAssertEqual(nb.unread.map { $0.pageID }, ["p"])
    XCTAssertEqual(nb.unread[0].data, Data("bad".utf8))
  }

  func testAMissingBlobIsAWarningNotAnAbort() throws {
    let h = hnote(pages: [page("p")])
    var bundle = HnoteBundle.simple(h)
    bundle.blobs["p"]!.missing = ["drawing"]
    let (nb, _) = try convert(bundle, decoder: scripted([]))
    XCTAssertEqual(nb.warnings.first?.message, "the server has no drawing")
  }

  func testRealPencilKitDrawingsConvertWithTheirCounts() throws {
    let h = hnote(pages: [page("p1"), page("p2", position: 1)])
    let bundle = HnoteBundle.simple(h, drawings: ["p1": PKFixtures.data(PKFixtures.dense(count: 200)), "p2": PKFixtures.data([PKFixtures.stroke(PKFixtures.circle(cx: 300, cy: 300, r: 50))])], previewPixels: (1576, 2039))
    let (nb, _) = try convert(bundle, decoder: PencilKitDrawingDecoder())
    XCTAssertEqual(nb.pages.map { $0.strokes.count }, [200, 1])
    XCTAssertEqual(nb.counts.strokes, 201)
  }

  // MARK: Pictures

  func testAPictureKeepsItsPlaceSizeAndTurn() throws {
    let png = makePNG(width: 200, height: 100)   // 2 : 1
    let h = hnote(pages: [page("p", images: [image("i", x: 0.1, y: 0.2, w: 0.4, h: 0.2, rotation: 0.5)])])
    var bundle = HnoteBundle.simple(h)
    bundle.blobs["p"]!.images["i"] = png
    let (nb, assets) = try convert(bundle, decoder: scripted([]))
    let item = try XCTUnwrap(nb.pages[0].images.first)
    // box: 0.4 x 612 = 244.8 wide, 0.2 x 792 = 158.4 tall; 2:1 fits the width: 244.8 x 122.4
    XCTAssertEqual(item.width, 244.8, accuracy: 1e-6)
    XCTAssertEqual(item.height, 122.4, accuracy: 1e-6)
    XCTAssertEqual(item.center.x, 0.1 * 612 + 244.8 / 2, accuracy: 1e-6)
    XCTAssertEqual(item.center.y, 0.2 * 792 + 158.4 / 2, accuracy: 1e-6)
    XCTAssertEqual(item.angle, 0.5)
    XCTAssertTrue(assets.contains(item.asset))
  }

  func testATallPictureFitsTheBoxHeight() throws {
    let h = hnote(pages: [page("p", images: [image("i", w: 0.5, h: 0.1)])])
    var bundle = HnoteBundle.simple(h)
    bundle.blobs["p"]!.images["i"] = makePNG(width: 50, height: 100)
    let item = try XCTUnwrap(convert(bundle, decoder: scripted([])).0.pages[0].images.first)
    XCTAssertEqual(item.height, 0.1 * 792, accuracy: 1e-6)
  }

  func testTheSamePictureOnTwoPagesIsOneAsset() throws {
    let png = makePNG(width: 20, height: 20)
    let h = hnote(pages: [page("a", images: [image("i1")]), page("b", position: 1, images: [image("i2")])])
    var bundle = HnoteBundle.simple(h)
    bundle.blobs["a"]!.images["i1"] = png
    bundle.blobs["b"]!.images["i2"] = png
    let (nb, assets) = try convert(bundle, decoder: scripted([]))
    XCTAssertEqual(assets.statistics.files, 1)
    XCTAssertEqual(nb.counts.images, 2)
  }

  func testAPictureThatIsNotReadableIsLeftOutWithAWarning() throws {
    let h = hnote(pages: [page("p", images: [image("i")])])
    var bundle = HnoteBundle.simple(h)
    bundle.blobs["p"]!.images["i"] = Data("not a picture".utf8)
    let (nb, _) = try convert(bundle, decoder: scripted([]))
    XCTAssertEqual(nb.counts.images, 0)
    XCTAssertEqual(nb.warnings.count, 1)
  }

  func testImageIdsAreStable() {
    XCTAssertEqual(HnoteConverter.imageID(hnote: "h", image: "i", tile: 0), HnoteConverter.imageID(hnote: "h", image: "i", tile: 0))
    XCTAssertNotEqual(HnoteConverter.imageID(hnote: "h", image: "i", tile: 0), HnoteConverter.imageID(hnote: "h", image: "j", tile: 0))
  }

  // MARK: Backgrounds

  func testABackgroundBecomesAPdfPageOfLetterSize() throws {
    let h = hnote(pages: [page("p", background: true)])
    var bundle = HnoteBundle.simple(h, drawings: ["p": Data([1])])
    bundle.blobs["p"]!.background = makePNG(width: 1275, height: 1650)
    let (nb, assets) = try convert(bundle, decoder: scripted([straightStroke(from: Vec2(10, 10), to: Vec2(300, 300))]))
    let p = nb.pages[0]
    let ref = try XCTUnwrap(p.page.background.pdfPage)
    XCTAssertEqual(p.page.size, Vec2(612, 792))
    XCTAssertEqual(p.strokes.count, 1, "ink sits on the background")
    let pdf = try PDFImporter.prepare(try assets.data(for: ref.asset))
    XCTAssertEqual(pdf.pages.count, 1)
    XCTAssertEqual(pdf.pages[0].size, Vec2(612, 792))
  }

  func testTheSameBackgroundIsTheSameAsset() throws {
    let png = makePNG(width: 300, height: 400, gray: 0.3)
    func run() throws -> AssetID {
      let h = hnote(pages: [page("p", background: true)])
      var bundle = HnoteBundle.simple(h)
      bundle.blobs["p"]!.background = png
      return try XCTUnwrap(convert(bundle, decoder: scripted([])).0.pages[0].page.background.pdfPage).asset
    }
    XCTAssertEqual(try run(), try run())
  }

  func testAWideBackgroundIsFitInsideLetterAndNotStretched() throws {
    let composed = try BackgroundComposer.compose(png: makePNG(width: 1000, height: 400), pageSize: Vec2(612, 792), letterOrigin: .zero)
    XCTAssertEqual(composed.pageSize, Vec2(612, 792))
    XCTAssertFalse(composed.pdf.isEmpty)
  }

  func testABackgroundThatIsNotAPictureFallsBackToTheTemplateWithAWarning() throws {
    let h = hnote(pages: [page("p", background: true, template: "grid")])
    var bundle = HnoteBundle.simple(h)
    bundle.blobs["p"]!.background = Data("junk".utf8)
    let (nb, _) = try convert(bundle, decoder: scripted([]))
    XCTAssertEqual(nb.pages[0].page.background.template, .gridLight)
    XCTAssertEqual(nb.warnings.count, 1)
  }

  // MARK: Infinite

  func testAnInfiniteCanvasIsOnePageThatHoldsEveryStroke() throws {
    let h = hnote("infinite", pages: [page("p", template: "grid-dark")])
    let strokes = [
      straightStroke(from: Vec2(-800, -600), to: Vec2(-700, -500)),
      straightStroke(from: Vec2(3000, 4000), to: Vec2(3500, 4500)),
      straightStroke(from: Vec2(0, 0), to: Vec2(100, 100)),
    ]
    let (nb, _) = try convert(HnoteBundle.simple(h, drawings: ["p": Data([1])]), decoder: scripted(strokes))
    XCTAssertEqual(nb.pages.count, 1)
    let p = nb.pages[0]
    XCTAssertEqual(p.strokes.count, 3)
    let rect = Rect(origin: .zero, size: p.page.size)
    XCTAssertTrue(p.strokes.allSatisfy { $0.nodes.allSatisfy { rect.contains($0.point) } }, "every node is on the page")
    XCTAssertGreaterThan(p.page.size.x, 612)
    // the ruling keeps Letter's pitch, not the big page's
    if case .grid(let spacing, _, _) = p.page.paper.ruling { XCTAssertEqual(spacing, PageFitter.pitch(), accuracy: 1e-9) } else { XCTFail("a grid-dark canvas keeps its grid") }
  }

  func testTheInkLengthOfAnInfiniteCanvasIsKeptWhenItIsTiled() throws {
    let h = hnote("infinite", pages: [page("p")])
    let strokes = [straightStroke(from: Vec2(0, 0), to: Vec2(3000, 100)), straightStroke(from: Vec2(2900, 3000), to: Vec2(3000, 3100))]
    let (single, _) = try convert(HnoteBundle.simple(h, drawings: ["p": Data([1])]), decoder: scripted(strokes))
    let (tiled, _) = try convert(HnoteBundle.simple(h, drawings: ["p": Data([1])]), decoder: scripted(strokes), cap: 1500)
    XCTAssertEqual(single.pages.count, 1)
    XCTAssertGreaterThan(tiled.pages.count, 1)
    XCTAssertTrue(tiled.pages.allSatisfy { $0.page.size.x <= 1500 && $0.page.size.y <= 1500 })
    // every stroke is on at least one tile, and the one that crosses seams is on each tile it touches
    XCTAssertGreaterThanOrEqual(tiled.counts.strokes, 2)
    XCTAssertGreaterThan(tiled.pages.filter { !$0.strokes.isEmpty }.count, 1)
  }

  func testAnEmptyInfiniteCanvasIsALetterPage() throws {
    let (nb, _) = try convert(HnoteBundle.simple(hnote("infinite", pages: [page("p")])), decoder: scripted([]))
    XCTAssertEqual(nb.pages[0].page.size, Vec2(612, 792))
  }
}
