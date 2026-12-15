import XCTest
@testable import InkCore

/// ravenh's page templates in the ink model: the string factory, the page-relative ruling, the
/// per-page template and the template new pages get.
final class TemplateTests: XCTestCase {
  // MARK: The factory (ravenh's strings)

  func testEveryRavenhStringIsUnderstood() {
    let table: [(String, PageTemplate.Pattern, PageTemplate.Tone)] = [
      ("blank", .blank, .light), ("grid", .grid, .light), ("lined", .lined, .light),
      ("dark", .blank, .dark), ("grid-dark", .grid, .dark), ("lined-dark", .lined, .dark),
      ("blank-dark", .blank, .dark),
    ]
    for (string, pattern, tone) in table {
      let t = PageTemplate(string: string)
      XCTAssertEqual(t.pattern, pattern, string)
      XCTAssertEqual(t.tone, tone, string)
      XCTAssertEqual(PageBackground(templateString: string).template, t, string)
    }
  }

  func testEmptyAndUnknownStringsAreBlank() {
    XCTAssertEqual(PageTemplate(string: ""), .blankLight)
    XCTAssertEqual(PageTemplate(string: "nonsense"), .blankLight)
    XCTAssertEqual(PageTemplate(string: "Grid"), .blankLight, "ravenh matches exactly")
    XCTAssertEqual(PageTemplate(string: "dotted"), .blankLight)
    // ravenh: the fill follows the "-dark" suffix even when the pattern is unknown.
    XCTAssertEqual(PageTemplate(string: "dotted-dark"), .blankDark)
    XCTAssertEqual(PageTemplate(string: "-dark"), .blankDark)
    XCTAssertEqual(PageBackground(templateString: "").paper(pageWidth: 612).ruling, .none)
  }

  func testStringsRoundTripAndMatchRavenhsSpelling() {
    XCTAssertEqual(PageTemplate.all.map(\.string), ["blank", "grid", "dark", "grid-dark", "lined", "lined-dark"])
    for t in PageTemplate.all { XCTAssertEqual(PageTemplate(string: t.string), t) }
    // ravenh's picker labels, in its order, then the legacy lined pair.
    XCTAssertEqual(PageTemplate.all.map(\.label), ["blank light", "grid light", "blank dark", "grid dark", "lined light", "lined dark"])
    XCTAssertEqual(Set(PageTemplate.all).count, 6)
    // The picker offers ravenh's four; lined is drawn (and parsed) but not offered, as in ravenh.
    XCTAssertEqual(PageTemplate.picker.map(\.label), ["blank light", "grid light", "blank dark", "grid dark"])
  }

  // MARK: Fills, colours, ruling

  func testPapersMatchRavenhsColours() {
    let light = PageTemplate.gridLight.paper(pageWidth: 612)
    XCTAssertEqual(light.fill, RGBA(1, 1, 1))
    guard case .grid(_, _, let lightLine) = light.ruling else { return XCTFail("grid light has a grid") }
    XCTAssertEqual(lightLine, RGBA(0, 0, 0, 0.16))

    let dark = PageTemplate.gridDark.paper(pageWidth: 612)
    XCTAssertEqual(dark.fill, RGBA(hex: 0x2B2B2B))
    guard case .grid(_, _, let darkLine) = dark.ruling else { return XCTFail("grid dark has a grid") }
    XCTAssertEqual(darkLine, RGBA(1, 1, 1, 0.17))

    XCTAssertEqual(PageTemplate.blankLight.paper(pageWidth: 612), PaperSpec(fill: RGBA(1, 1, 1), ruling: .none))
    XCTAssertEqual(PageTemplate.blankDark.paper(pageWidth: 612), PaperSpec(fill: RGBA(hex: 0x2B2B2B), ruling: .none))
    guard case .lined(_, _, let lined) = PageTemplate.linedLight.paper(pageWidth: 612).ruling else { return XCTFail("lined has lined rules") }
    XCTAssertEqual(lined, RGBA(0, 0, 0, 0.16))
    guard case .lined = PageTemplate.linedDark.paper(pageWidth: 612).ruling else { return XCTFail("lined dark has lined rules") }
  }

  func testGridPitchAndLineWidthAreFractionsOfThePageWidth() {
    let grid = PageGrid.goodNotes
    XCTAssertEqual(grid.cellsAcross, 37.4)
    for width in [306.0, 612, 1224, 5000] {
      XCTAssertEqual(width / grid.pitch(pageWidth: width), 37.4, accuracy: 1e-9, "37.4 cells across at any width")
      XCTAssertEqual(grid.lineWidth(pageWidth: width) / width, 2.0 / 1688.0, accuracy: 1e-12, "lines are 2/1688 of the page width")
    }
    XCTAssertEqual(grid.pitch(pageWidth: 612), 16.363636, accuracy: 1e-5)
    XCTAssertEqual(grid.lineWidth(pageWidth: 612), 0.725118, accuracy: 1e-5)
    // Cells down on a Letter page: ravenh's 37.4 x 48.4.
    XCTAssertEqual(PageSize.letter.y / grid.pitch(pageWidth: PageSize.letter.x), 48.4, accuracy: 0.05)
  }

  func testThePaperCarriesTheRulingInPageUnitsForThatPage() {
    for template in [PageTemplate.gridLight, .gridDark] {
      for width in [612.0, 400] {
        guard case .grid(let spacing, let lineWidth, _) = template.paper(pageWidth: width).ruling else { return XCTFail("grid") }
        XCTAssertEqual(spacing, width / 37.4, accuracy: 1e-9)
        XCTAssertEqual(lineWidth, width * 2 / 1688, accuracy: 1e-9)
      }
    }
    // The page derives its paper from its own width.
    let page = Page(size: Vec2(400, 500), background: .template(.gridDark))
    guard case .grid(let spacing, _, _) = page.paper.ruling else { return XCTFail("grid") }
    XCTAssertEqual(spacing, 400 / 37.4, accuracy: 1e-9)
  }

  func testTheOldTwoPapersStillExistAsDarkTemplates() {
    XCTAssertEqual(PaperTemplate.blank.pageTemplate, .blankDark)
    XCTAssertEqual(PaperTemplate.grid.pageTemplate, .gridDark)
    XCTAssertEqual(Page().background, .custom(PageTemplate.gridDark.paper(pageWidth: PageSize.standard.x)))
    XCTAssertEqual(PageSize.standard, PageSize.letter)
    XCTAssertEqual(PageSize.letter.x / PageSize.letter.y, 8.5 / 11, accuracy: 0.002, "ravenh's page aspect")
  }

  // MARK: Per page, and for new pages

  final class Spy: DocumentObserver {
    var changes: [DocumentChange] = []
    func document(_ document: Document, didChange change: DocumentChange) { changes.append(change) }
  }

  func testSettingATemplateChangesThatPageAndTheNewPageTemplate() {
    let doc = Document(pageCount: 3, template: PageTemplate.blankLight)
    let spy = Spy()
    doc.observers.add(spy)
    doc.setTemplate(.linedDark, forPageAt: 1)
    XCTAssertEqual(doc.pages.map { $0.background.templateString }, ["blank", "lined-dark", "blank"])
    XCTAssertEqual(doc.pages[1].paper, PageTemplate.linedDark.paper(pageWidth: 612))
    XCTAssertEqual(doc.newPageTemplate, .linedDark)
    // The page changed, and so did the template of pages added next (a saved notebook keeps both).
    XCTAssertEqual(spy.changes, [.pageChanged(index: 1), .newPageTemplateChanged])
    // The same template again is no change.
    doc.setTemplate(.linedDark, forPageAt: 1)
    XCTAssertEqual(spy.changes.count, 2)
    // Only the new-page template changes: page 0 already has the template picked for it.
    doc.setTemplate(.blankLight, forPageAt: 0)
    XCTAssertEqual(Array(spy.changes.dropFirst(2)), [.newPageTemplateChanged])
    XCTAssertEqual(doc.newPageTemplate, .blankLight)
  }

  func testPulledInPagesUseTheNewPageTemplate() {
    let doc = Document(pageCount: 2, template: PageTemplate.gridDark)
    doc.setTemplate(.gridLight, forPageAt: 0)
    let page = doc.addPage()
    XCTAssertEqual(page.background.template, .gridLight)
    XCTAssertEqual(doc.pages.map { $0.background.templateString }, ["grid", "grid-dark", "grid"])
    // A later switch of one page does not rewrite the others.
    doc.setTemplate(.blankDark, forPageAt: 2, andNewPages: false)
    XCTAssertEqual(doc.newPageTemplate, .gridLight)
    XCTAssertEqual(doc.addPage().background.template, .gridLight)
  }

  func testTheSessionSwitchesThePageInTheMiddleOfTheScreen() {
    let doc = Document(pageCount: 4, template: PageTemplate.gridDark)
    let session = NotebookSession(document: doc, viewport: Vec2(834, 1194))
    let layoutBefore = session.layout
    XCTAssertEqual(session.currentPageIndex, 0)
    // Look at page 3 (index 2).
    let target = session.layout.frames[2].rect
    session.movement.jump(to: Camera(centre: Vec2(target.mid.x, target.mid.y), zoom: session.movement.limits.fitZoom, viewport: Vec2(834, 1194)))
    XCTAssertEqual(session.currentPageIndex, 2)
    session.setTemplate(.linedLight)
    XCTAssertEqual(doc.pages.map { $0.background.templateString }, ["grid-dark", "grid-dark", "lined", "grid-dark"])
    XCTAssertEqual(session.layout, layoutBefore, "a template switch moves nothing")
    let readout = DiagnosticsSnapshot.parse(session.diagnostics(frame: FrameStatistics(slot: 1.0 / 60).snapshot(now: 0)).readout)
    XCTAssertEqual(readout["template"], "lined")
    XCTAssertEqual(readout["newtemplate"], "lined")
  }

  /// Steps 2-5 wrote grid dark's lines in opaque #4A4A4F: such a page is grid dark, and so is ravenh's colour; any other line colour is not.
  func testOldGridDarkLinesMatchGridDark() {
    func grid(_ color: RGBA) -> PaperSpec { PaperSpec(fill: RGBA(hex: 0x2B2B2B), ruling: .grid(spacing: 595 / 37.4, lineWidth: 0.7, color: color)) }
    XCTAssertEqual(PageTemplate.matching(grid(RGBA(hex: 0x4A4A4F)), pageWidth: 595), .gridDark)
    XCTAssertEqual(PageTemplate.matching(grid(RGBA(1, 1, 1, 0.17)), pageWidth: 595), .gridDark)
    XCTAssertNil(PageTemplate.matching(grid(RGBA(hex: 0x4A4A50)), pageWidth: 595))
    XCTAssertNil(PageTemplate.matching(PaperSpec(fill: RGBA(hex: 0xFFFFFF), ruling: .grid(spacing: 595 / 37.4, lineWidth: 0.7, color: RGBA(hex: 0x4A4A4F))), pageWidth: 595), "only grid dark had that line")
  }
}
