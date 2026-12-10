import XCTest
@testable import InkCore

final class ArchiveTests: XCTestCase {
  func makeNotebook() -> (Document, StrokeStore) {
    let doc = Document(pageCount: 3)
    let store = StrokeStore()
    SampleContent.fillWithHandwriting(page: doc.pages[0], count: 120, seed: 1, store: store)
    SampleContent.addCalibration(to: doc.pages[1], store: store)
    // page 3 stays empty; page 2 also gets a dot
    store.append(Stroke(id: store.makeStrokeID(), color: InkColor(r: 1, g: 2, b: 3, a: 4), nodes: [StrokeNode(x: 1.5, y: 2.5, r: 0.75)]), to: doc.pages[1].id)
    return (doc, store)
  }

  func testRoundTripIsExact() throws {
    let (doc, store) = makeNotebook()
    let data = NotebookArchive.encode(document: doc, strokes: store)
    let back = try NotebookArchive.decode(data)
    XCTAssertEqual(back.pages, doc.pages)
    for page in doc.pages {
      XCTAssertEqual(back.strokes[page.id] ?? [], store.strokes(on: page.id)?.strokes ?? [], "page \(page.id)")
    }
    // Same bytes again from the decoded content.
    let doc2 = Document(pages: back.pages)
    let store2 = StrokeStore()
    back.apply(to: doc2, strokes: store2)
    XCTAssertEqual(NotebookArchive.encode(document: doc2, strokes: store2), data)
  }

  func testEmptyNotebookAndBlankPaperRoundTrip() throws {
    let doc = Document(pages: [Page(paper: PaperTemplate.blank.makePaper())])
    let back = try NotebookArchive.decode(NotebookArchive.encode(document: doc, strokes: StrokeStore()))
    XCTAssertEqual(back.pages, doc.pages)
    XCTAssertTrue(back.strokes.isEmpty)
  }

  func testExtremeValuesSurvive() throws {
    let doc = Document(pageCount: 1)
    let store = StrokeStore()
    let nodes = [StrokeNode(x: -1e6, y: 1e-7, r: 0), StrokeNode(x: .infinity, y: -0.0, r: 3.4e38), StrokeNode(x: 3, y: 4, r: 1)]
    store.append(Stroke(id: StrokeID(UInt64.max - 5), color: InkColor(packed: 0xDEADBEEF), nodes: nodes), to: doc.pages[0].id)
    store.append(Stroke(id: StrokeID(2), color: InkColor(packed: 1), nodes: []), to: doc.pages[0].id)
    let back = try NotebookArchive.decode(NotebookArchive.encode(document: doc, strokes: store))
    let list = back.strokes[doc.pages[0].id]!
    XCTAssertEqual(list.map { $0.id.raw }, [UInt64.max - 5, 2])
    XCTAssertEqual(list[0].nodes[1].x, .infinity)
    XCTAssertEqual(list[0].nodes[1].y.bitPattern, (-0.0 as Float).bitPattern)
    XCTAssertEqual(list[1].nodes.count, 0)
  }

  func testFileIsCompactAndColumnar() throws {
    let (doc, store) = makeNotebook()
    let data = NotebookArchive.encode(document: doc, strokes: store)
    let nodes = store.strokes(on: doc.pages[0].id)!.strokes.reduce(0) { $0 + $1.nodes.count }
    XCTAssertEqual(Array(data.prefix(4)), Array("RINK".utf8))
    XCTAssertLessThan(Double(data.count), Double(nodes) * 12 * 1.3 + 4000, "about 12 bytes a node plus small columns")
  }

  func testVersionHandling() throws {
    let (doc, store) = makeNotebook()
    var data = NotebookArchive.encode(document: doc, strokes: store)
    // A newer version is refused as such (and its checksum is not even looked at).
    data[4] = UInt8(NotebookArchive.currentVersion + 1)
    XCTAssertThrowsError(try NotebookArchive.decode(data)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .unsupportedVersion(NotebookArchive.currentVersion + 1)) }
    data[4] = 0
    XCTAssertThrowsError(try NotebookArchive.decode(data))
  }

  func testDamageIsAnErrorNotACrash() throws {
    let (doc, store) = makeNotebook()
    let data = NotebookArchive.encode(document: doc, strokes: store)
    XCTAssertThrowsError(try NotebookArchive.decode(Data())) { XCTAssertEqual($0 as? NotebookArchive.Failure, .badMagic) }
    XCTAssertThrowsError(try NotebookArchive.decode(Data("NOPE....".utf8))) { XCTAssertEqual($0 as? NotebookArchive.Failure, .badMagic) }
    var flipped = data
    flipped[flipped.count / 2] ^= 0xFF
    XCTAssertThrowsError(try NotebookArchive.decode(flipped)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .checksumMismatch) }
    for cut in [8, 20, data.count / 2, data.count - 1] {
      XCTAssertThrowsError(try NotebookArchive.decode(data.prefix(cut)), "cut at \(cut)")
    }
    // Garbage that has a valid checksum still must not trap.
    var rng = SplitMix64(seed: 11)
    for _ in 0..<50 {
      var junk = Data("RINK".utf8)
      junk.append(contentsOf: [1, 0, 0, 0])
      for _ in 0..<Int(rng.uniform(0, 80)) { junk.append(UInt8(truncatingIfNeeded: rng.next())) }
      var w = ByteWriter()
      w.bytes(junk)
      w.u32(CRC32.checksum(junk))
      _ = try? NotebookArchive.decode(w.data)
    }
  }

  func testFutureBytesInAPagePayloadAreSkipped() throws {
    let doc = Document(pageCount: 1)
    let store = StrokeStore()
    SampleContent.fillWithHandwriting(page: doc.pages[0], count: 5, seed: 2, store: store)
    var w = ByteWriter()
    w.bytes(NotebookArchive.magic)
    w.u16(UInt16(NotebookArchive.currentVersion)); w.u16(0); w.u32(1)
    let newPageTemplate = Data(doc.newPageTemplate.string.utf8)
    w.varint(UInt64(newPageTemplate.count)); w.bytes(newPageTemplate)
    var payload = NotebookArchive.encodePage(doc.pages[0], strokes: store.strokes(on: doc.pages[0].id)!.strokes)
    payload.append(contentsOf: [9, 9, 9, 9, 9])   // a later version's extra column
    w.u32(UInt32(payload.count))
    w.bytes(payload)
    w.u32(CRC32.checksum(w.data))
    let back = try NotebookArchive.decode(w.data)
    XCTAssertEqual(back.strokes[doc.pages[0].id]?.count, 5)
  }

  // MARK: Templates (version 2)

  func testEveryTemplateRoundTripsOnItsPageAndTheNewPageTemplateToo() throws {
    for template in PageTemplate.all {
      for next in PageTemplate.all {
        let doc = Document(pageCount: 2, template: template)
        doc.newPageTemplate = next
        let back = try NotebookArchive.decode(NotebookArchive.encode(document: doc, strokes: StrokeStore()))
        XCTAssertEqual(back.pages, doc.pages, template.string)
        XCTAssertEqual(back.pages.map { $0.background.template }, [template, template])
        XCTAssertEqual(back.pages.map(\.paper), doc.pages.map(\.paper), "the paper follows the template")
        XCTAssertEqual(back.newPageTemplate, next)
      }
    }
  }

  func testMixedTemplatesAndACustomPaperRoundTrip() throws {
    let custom = PaperSpec(fill: RGBA(hex: 0x4080C0), ruling: .lined(spacing: 12, lineWidth: 0.5, color: RGBA(hex: 0xFF0000)))
    let doc = Document(pages: [Page(background: .template(.linedLight)), Page(background: .template(.gridLight)), Page(paper: custom), Page(background: .template(.blankDark))])
    let back = try NotebookArchive.decode(NotebookArchive.encode(document: doc, strokes: StrokeStore()))
    XCTAssertEqual(back.pages, doc.pages)
    XCTAssertNil(back.pages[2].background.template, "a custom paper stays custom")
    XCTAssertEqual(back.pages[2].paper, custom, "lined is stored, and so are the 8-bit colours")
  }

  func testApplyingAFileGivesTheDocumentItsNewPageTemplateAndItsPages() throws {
    let doc = Document(pageCount: 2, template: .linedDark)
    doc.newPageTemplate = .gridLight
    let back = try NotebookArchive.decode(NotebookArchive.encode(document: doc, strokes: StrokeStore()))
    let target = Document(pageCount: 1, template: .blankLight)
    back.apply(to: target, strokes: StrokeStore())
    XCTAssertEqual(target.pages, doc.pages)
    XCTAssertEqual(target.newPageTemplate, .gridLight)
    XCTAssertEqual(target.addPage().background.template, .gridLight)
  }

  /// A version 1 file, written the way step 2 wrote it: no template strings, no lined. A page whose paper is a
  /// template's (step 2 wrote grid dark and blank dark only) comes back as that template, any other paper stays
  /// custom exactly as stored, and the file leaves the document's new-page template alone.
  func testAVersion1FileStillLoadsAndItsTemplatesAreRecognised() throws {
    func payload(id: UUID, fill: RGBA, grid: (spacing: Double, lineWidth: Double, color: RGBA)?) -> Data {
      var page = ByteWriter()
      withUnsafeBytes(of: id.uuid) { page.bytes(Data($0)) }
      page.f64(595); page.f64(842)
      page.u32(InkColor(fill).packed)
      if let grid {
        page.u8(1)
        page.f64(grid.spacing); page.f64(grid.lineWidth)
        page.u32(InkColor(grid.color).packed)
      } else {
        page.u8(0)
      }
      page.varint(0)
      return page.data
    }
    let ids = [UUID(), UUID(), UUID(), UUID()]
    let payloads = [
      payload(id: ids[0], fill: RGBA(hex: 0x2B2B2B), grid: (595 / 37.4, 0.7, RGBA(hex: 0x4A4A4F))),   // grid dark, as steps 2-5 wrote it
      payload(id: ids[1], fill: RGBA(hex: 0x2B2B2B), grid: nil),                                    // blank dark
      payload(id: ids[2], fill: RGBA(hex: 0x123456), grid: nil),                                    // some other paper
      payload(id: ids[3], fill: RGBA(hex: 0x2B2B2B), grid: (30, 0.7, RGBA(1, 1, 1, 0.17))),         // a grid at another pitch
    ]
    var file = ByteWriter()
    file.bytes(NotebookArchive.magic)
    file.u16(1); file.u16(0); file.u32(UInt32(payloads.count))
    for p in payloads { file.u32(UInt32(p.count)); file.bytes(p) }
    file.u32(CRC32.checksum(file.data))

    let back = try NotebookArchive.decode(file.data)
    XCTAssertEqual(back.pages.map { $0.id.raw }, ids)
    XCTAssertEqual(back.pages.map { $0.background.templateString }, ["grid-dark", "dark", nil, nil])
    XCTAssertEqual(back.pages.map(\.size), Array(repeating: Vec2(595, 842), count: 4), "a page keeps the size it was saved with")
    XCTAssertEqual(back.pages[0].paper, PageTemplate.gridDark.paper(pageWidth: 595))
    XCTAssertEqual(back.pages[2].paper.fill, RGBA(hex: 0x123456))
    guard case .grid(let spacing, _, _) = back.pages[3].paper.ruling else { return XCTFail("the other grid is kept") }
    XCTAssertEqual(spacing, 30)
    XCTAssertNil(back.newPageTemplate)

    let target = Document(pageCount: 1, template: .blankLight)
    target.newPageTemplate = .gridLight
    back.apply(to: target, strokes: StrokeStore())
    XCTAssertEqual(target.pages, back.pages)
    XCTAssertEqual(target.newPageTemplate, .gridLight, "a version 1 file leaves the default as the app had it")
  }

  func testCRC32KnownValue() {
    XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
  }

  func testVarintsRoundTrip() throws {
    var w = ByteWriter()
    let values: [UInt64] = [0, 1, 127, 128, 300, 1 << 35, UInt64.max]
    for v in values { w.varint(v) }
    for v in [Int64.min, -1, 0, 1, Int64.max] { w.signedVarint(v) }
    var r = ByteReader(w.data)
    for v in values { XCTAssertEqual(try r.varint(), v) }
    for v in [Int64.min, -1, 0, 1, Int64.max] { XCTAssertEqual(try r.signedVarint(), v) }
    XCTAssertEqual(r.remaining, 0)
  }

  func testSaveAndLoadAFile() throws {
    let (doc, store) = makeNotebook()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ink-test-\(UUID().uuidString).rink")
    defer { try? FileManager.default.removeItem(at: url) }
    try NotebookFile.save(document: doc, strokes: store, to: url)
    let doc2 = Document(pageCount: 1)
    let store2 = StrokeStore()
    try NotebookFile.load(from: url).apply(to: doc2, strokes: store2)
    XCTAssertEqual(doc2.pages, doc.pages)
    XCTAssertEqual(store2.totalStrokeCount, store.totalStrokeCount)
  }
}
