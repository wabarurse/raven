import XCTest
@testable import InkCore

/// PDF pages as pages: their size, their background, the notebook's pages going in and out (and the undo of an import), the layout of mixed
/// sizes, the page pulled in after a PDF page, the template picker on a PDF page.
final class PDFPageModelTests: XCTestCase {
  final class Spy: DocumentObserver {
    var changes: [DocumentChange] = []
    func document(_ document: Document, didChange change: DocumentChange) { changes.append(change) }
  }

  func asset(_ n: UInt8 = 7) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  func pdfPage(_ index: Int, size: Vec2 = Vec2(612, 792), asset n: UInt8 = 7) -> Page {
    Page(size: size, background: .pdf(PDFPageRef(asset: asset(n), index: index)))
  }

  // MARK: Size

  func testASizeIsTheCropBoxWithTheRotationApplied() {
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 612, boxHeight: 792, rotation: 0), Vec2(612, 792))
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 612, boxHeight: 792, rotation: 90), Vec2(792, 612), "a quarter turn swaps the sides")
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 612, boxHeight: 792, rotation: 180), Vec2(612, 792))
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 612, boxHeight: 792, rotation: 270), Vec2(792, 612))
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 612, boxHeight: 792, rotation: 450), Vec2(792, 612), "450 is a quarter turn")
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 612, boxHeight: 792, rotation: -90), Vec2(792, 612), "so is -90")
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 595.28, boxHeight: 841.89, rotation: 0).x, 595.28, accuracy: 1e-9, "no rounding: the PDF's own size")
  }

  func testAPageOutsideTheUsableRangeIsScaledUniformlyIntoIt() {
    let huge = PDFPageSizing.pageSize(boxWidth: 5000, boxHeight: 10000, rotation: 0)
    XCTAssertEqual(huge.y, 3200, accuracy: 1e-9)
    XCTAssertEqual(huge.x / huge.y, 0.5, accuracy: 1e-12, "the aspect is kept")
    let tiny = PDFPageSizing.pageSize(boxWidth: 50, boxHeight: 100, rotation: 0)
    XCTAssertEqual(tiny.y, 200, accuracy: 1e-9)
    XCTAssertEqual(tiny.x, 100, accuracy: 1e-9)
  }

  func testADegenerateBoxIsALetterPage() {
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: 0, boxHeight: 792, rotation: 0), PageSize.standard)
    XCTAssertEqual(PDFPageSizing.pageSize(boxWidth: .nan, boxHeight: 792, rotation: 0), PageSize.standard)
  }

  // MARK: Background

  func testAPDFBackgroundIsAWhiteSheetAndNotATemplate() {
    let page = pdfPage(3)
    XCTAssertEqual(page.background.pdfPage, PDFPageRef(asset: asset(), index: 3))
    XCTAssertTrue(page.background.isPDF)
    XCTAssertNil(page.background.template)
    XCTAssertNil(page.background.templateString)
    XCTAssertEqual(page.paper, PaperSpec(fill: RGBA(hex: 0xFFFFFF), ruling: .none))
    XCTAssertFalse(Page().background.isPDF)
    XCTAssertEqual(PDFPageRef(asset: asset(), index: -4).index, 0, "an index is never negative")
  }

  // MARK: Pages in and out

  func testInsertedPagesLandWhereAskedAndTheObserversAreTold() {
    let doc = Document(pageCount: 3)
    let spy = Spy()
    doc.observers.add(spy)
    let new = [pdfPage(0), pdfPage(1)]
    doc.insertPages(new, at: 1)
    XCTAssertEqual(doc.pages.count, 5)
    XCTAssertEqual(doc.pages[1].id, new[0].id)
    XCTAssertEqual(doc.pages[2].id, new[1].id)
    XCTAssertEqual(spy.changes, [.pagesInserted(index: 1, count: 2)])
    doc.insertPages([pdfPage(2)], at: 99)
    XCTAssertEqual(doc.pages.last?.background.pdfPage?.index, 2, "past the end clamps to the end")
    doc.insertPages([], at: 0)
    XCTAssertEqual(spy.changes.count, 2, "nothing inserted, nothing said")
  }

  func testRemovedPagesGoAndANotebookKeepsAtLeastOne() {
    let doc = Document(pageCount: 2)
    let new = [pdfPage(0), pdfPage(1)]
    doc.insertPages(new, at: 2)
    let spy = Spy()
    doc.observers.add(spy)
    let removed = doc.removePages(ids: Set(new.map { $0.id }))
    XCTAssertEqual(removed?.index, 2)
    XCTAssertEqual(removed?.count, 2)
    XCTAssertEqual(doc.pages.count, 2)
    XCTAssertEqual(spy.changes, [.pagesRemoved(index: 2, count: 2)])
    XCTAssertNil(doc.removePages(ids: Set(doc.pages.map { $0.id })), "never the last page")
    XCTAssertEqual(doc.pages.count, 2)
    XCTAssertNil(doc.removePages(ids: [PageID()]), "an unknown page is nothing")
  }

  func testAPagePulledInAfterAPDFPageIsALetterPageOfTheNewPageTemplate() {
    let doc = Document(pages: [pdfPage(0, size: Vec2(842, 595))])
    doc.newPageTemplate = .gridLight
    let added = doc.addPage()
    XCTAssertEqual(added.size, PageSize.letter, "not another page of the PDF's size")
    XCTAssertEqual(added.background.template, .gridLight)
    XCTAssertEqual(doc.addPage().size, PageSize.letter)
  }

  func testTheTemplatePickerLeavesAPDFPageAndChangesTheNewPageTemplate() {
    let doc = Document(pages: [Page(background: .template(.blankDark)), pdfPage(0)])
    let spy = Spy()
    doc.observers.add(spy)
    doc.setTemplate(.gridLight, forPageAt: 1)
    XCTAssertTrue(doc.pages[1].background.isPDF, "the PDF stays the page's background")
    XCTAssertEqual(doc.newPageTemplate, .gridLight, "pages pulled in next take the pick")
    XCTAssertEqual(spy.changes, [.newPageTemplateChanged])
    doc.setTemplate(.blankLight, forPageAt: 0)
    XCTAssertEqual(doc.pages[0].background.template, .blankLight, "an ordinary page still changes")
  }

  // MARK: Layout of mixed sizes

  func testPagesOfMixedSizesAreStackedAndCentredOnTheWidest() {
    let pages = [pdfPage(0, size: Vec2(612, 792)), pdfPage(1, size: Vec2(842, 595)), pdfPage(2, size: Vec2(792, 612)), Page()]
    let layout = NotebookLayout(pages: pages)
    XCTAssertEqual(layout.content.width, 842)
    let lefts: [Double] = [115, 0, 25, 115]
    let widths: [Double] = [612, 842, 792, 612]
    XCTAssertEqual(layout.frames.map { $0.rect.minX }, lefts)
    XCTAssertEqual(layout.frames.map { $0.rect.width }, widths)
    for i in 1..<pages.count {
      XCTAssertEqual(layout.frames[i].rect.minY - layout.frames[i - 1].rect.maxY, layout.metrics.pageGap, accuracy: 1e-9, "the gap is the same between any two pages")
    }
    XCTAssertEqual(layout.frames[0].rect.minY, layout.metrics.topPadding)
    let pagesHeight: Double = 792 + 595 + 612 + 792
    let expectedHeight = layout.metrics.topPadding + pagesHeight + 3 * layout.metrics.pageGap + layout.metrics.bottomPadding
    XCTAssertEqual(layout.content.height, expectedHeight, accuracy: 1e-9)
  }

  func testTheFitIsByTheWidthOfTheWidestPageLikeAnyOtherNotebook() {
    let wide = NotebookLayout(pages: [pdfPage(0, size: Vec2(842, 595)), Page()])
    let viewport = Vec2(834, 1194)
    let limits = CameraLimits(layout: wide, viewport: viewport)
    XCTAssertEqual(limits.fitZoom, PageFit.zoom(viewportWidth: 834, contentWidth: 842, fraction: PageFit.minimumPageWidthFraction), accuracy: 1e-12)
    let plain = CameraLimits(layout: NotebookLayout(pages: [Page(), Page()]), viewport: viewport)
    XCTAssertEqual(plain.fitZoom, PageFit.zoom(viewportWidth: 834, contentWidth: 612, fraction: PageFit.minimumPageWidthFraction), accuracy: 1e-12)
    XCTAssertEqual(limits.maxZoom, plain.maxZoom, "the greatest zoom is in absolute page units whatever the pages are")
  }

  func testTheSessionRelaysOutWhenPagesComeAndGo() {
    let document = Document(pageCount: 2)
    let session = NotebookSession(document: document, viewport: Vec2(834, 1194))
    let new = [pdfPage(0, size: Vec2(842, 595)), pdfPage(1)]
    document.insertPages(new, at: 1)
    XCTAssertEqual(session.layout.frames.count, 4)
    XCTAssertEqual(session.layout.frames[1].id, new[0].id)
    XCTAssertEqual(session.layout.content.width, 842)
    _ = document.removePages(ids: Set(new.map { $0.id }))
    XCTAssertEqual(session.layout.frames.count, 2)
    XCTAssertEqual(session.layout.content.width, 612)
  }

  // MARK: The import is one undo step

  func testOneUndoTakesEveryPageOfAnImportOutAndRedoPutsTheSameBack() {
    let document = Document(pageCount: 3)
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let before = document.pages.map { $0.id }
    let new = (0..<4).map { pdfPage($0) }
    commands.perform(InsertPagesCommand(document: document, pages: new, at: 2))
    XCTAssertEqual(document.pages.count, 7)
    XCTAssertEqual(document.pages[2...5].map { $0.id }, new.map { $0.id })
    XCTAssertEqual(commands.nextUndoName, "pdf")
    XCTAssertEqual(commands.undoCount, 1, "one step for the whole file")

    XCTAssertTrue(commands.undo())
    XCTAssertEqual(document.pages.map { $0.id }, before)
    XCTAssertTrue(commands.redo())
    XCTAssertEqual(document.pages.count, 7)
    XCTAssertEqual(document.pages[2...5].map { $0.id }, new.map { $0.id }, "the same pages, in the same place")
    XCTAssertEqual(document.pages[2].background, new[0].background)
  }

  func testInkDrawnOnAnImportedPageIsUndoneBeforeTheImportIs() {
    let document = Document(pageCount: 1)
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let new = [pdfPage(0)]
    commands.perform(InsertPagesCommand(document: document, pages: new, at: 1))
    let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 10), radius: 1), to: StrokeNode(Vec2(50, 50), radius: 1)))
    commands.perform(AddStrokeCommand(stroke: stroke, page: new[0].id))
    XCTAssertTrue(commands.undo())
    XCTAssertEqual(document.pages.count, 2, "the first undo is the ink")
    XCTAssertNil(store.strokes(on: new[0].id)?.strokes.first)
    XCTAssertTrue(commands.undo())
    XCTAssertEqual(document.pages.count, 1)
  }
}
