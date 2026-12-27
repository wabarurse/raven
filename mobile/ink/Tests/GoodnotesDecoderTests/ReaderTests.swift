import XCTest
@testable import GoodnotesDecoder
import GoodnotesFixtures

final class GoodnotesReaderTests: XCTestCase {
  let white = GNColor(1, 1, 1)
  func node(_ x: Float, _ y: Float, _ r: Float = 1) -> GNNode { GNNode(x: x, y: y, r: r) }

  func read(_ fixture: GoodnotesFixture, keepRemoved: Bool = false) throws -> (GNDocument, DecodeReport) {
    let (d, r) = try GoodnotesReader(keepRemovedPages: keepRemoved).read(try ZipArchive(data: fixture.data()))
    return (d, r)
  }

  func fixture(_ pages: [GoodnotesFixture.Page]) -> GoodnotesFixture {
    let f = GoodnotesFixture()
    f.pages = pages
    return f
  }

  func testReadsTitlePagesStrokesColoursAndNodes() throws {
    let color = GNColor(0.4, 0.708, 0.953, 0.5)
    let f = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a0", items: [
      .stroke(color: color, start: node(10, 20, 0.5), segments: [(node(15, 25, 0.9), node(20, 20, 0.4)), (node(25, 15, 1), node(30, 20, 0.3))], z: 1)])])
    let (doc, report) = try read(f)
    XCTAssertEqual(doc.title, "Fixture notebook")
    XCTAssertEqual(doc.pages.count, 1)
    XCTAssertEqual(doc.pages[0].size, GNPoint(1122, 1452))
    guard case .stroke(let s)? = doc.pages[0].items.first?.content else { return XCTFail("a stroke") }
    XCTAssertEqual(s.color, color)
    XCTAssertEqual(s.start, node(10, 20, 0.5))
    XCTAssertEqual(s.segments.count, 2)
    XCTAssertEqual(s.segments[1].control, node(25, 15, 1))
    XCTAssertEqual(s.segments[1].end, node(30, 20, 0.3))
    XCTAssertEqual(report.pages[0].strokes, 1)
    XCTAssertEqual(report.pages[0].strokeNodes, 5)
    XCTAssertTrue(report.isClean)
  }

  /// Protobuf leaves a zero out: pure black ink is the colour message `{ 4: 1.0 }` and a stroke, a line or a page of it must read, not be "without a colour".
  func testOmittedZeroComponentsReadAsZero() throws {
    var page = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a0", items: [
      .stroke(color: GNColor(0, 0, 0, 1), start: node(0, 0, 0.5), segments: [(node(5, 0, 0.9), node(0, 7, 0.4))], z: 0),
      .line(color: GNColor(0, 0, 0.5, 1), from: GNPoint(0, 0), to: GNPoint(0, 40), width: 2, z: 1),
      .line(color: GNColor(0, 0, 0, 1), from: GNPoint(0, 0), to: GNPoint(30, 0), width: 2, z: 2)])
    page.attachment = nil
    page.colour = GNColor(0, 0, 0, 1)
    let (doc, report) = try read(fixture([page]))
    XCTAssertTrue(report.isClean, "\(report.unparsed) \(report.pages[0].unparsed)")
    guard case .stroke(let s)? = doc.pages[0].items.first?.content else { return XCTFail("the black stroke is read") }
    XCTAssertEqual(s.color, GNColor(0, 0, 0, 1))
    XCTAssertEqual(s.start, node(0, 0, 0.5))
    guard case .line(let l)? = doc.pages[0].items.dropFirst().first?.content else { return XCTFail("the line from the corner is read") }
    XCTAssertEqual(l.color, GNColor(0, 0, 0.5, 1))
    XCTAssertEqual(l.from, GNPoint(0, 0))
    XCTAssertEqual(l.to, GNPoint(0, 40))
    guard case .line(let across)? = doc.pages[0].items.last?.content else { return XCTFail("the second line") }
    XCTAssertEqual(across.to, GNPoint(30, 0))
    XCTAssertEqual(doc.pages[0].background, .plain(GNColor(0, 0, 0, 1)), "a black page")
    XCTAssertEqual(report.pages[0].strokes, 1)
    XCTAssertEqual(report.pages[0].lines, 2)
  }

  func testPagesFollowTheOrderKeyNotTheFileOrder() throws {
    let a = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(3), order: "Ow-bp", items: [])
    let b = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "47HcZ", items: [])
    let c = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "KZDZI", items: [])
    let (doc, report) = try read(fixture([a, b, c]))
    XCTAssertEqual(doc.pages.map { $0.id.uuidString }, [b.id, c.id, a.id].map { $0.uppercased() })
    XCTAssertEqual(report.pages.map { $0.order }, ["47HcZ", "KZDZI", "Ow-bp"])
  }

  func testItemsComeOutInZOrderWhateverTheirOrderInTheFile() throws {
    let items: [GoodnotesFixture.Item] = [
      .stroke(color: white, start: node(3, 3), segments: [], z: 30),
      .stroke(color: white, start: node(1, 1), segments: [], z: 0),
      .line(color: white, from: GNPoint(0, 0), to: GNPoint(5, 5), width: 1, z: 20),
      .stroke(color: white, start: node(2, 2), segments: [], z: 10),
    ]
    let (doc, _) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)]))
    XCTAssertEqual(doc.pages[0].items.map { $0.z }, [0, 10, 20, 30], "a z of 0 is left out of the file and still the bottom")
    if case .stroke(let s) = doc.pages[0].items[0].content { XCTAssertEqual(s.start.x, 1) } else { XCTFail() }
    if case .line = doc.pages[0].items[2].content {} else { XCTFail("the line is third") }
  }

  func testErasedAndEmptyItemsAreLeftOutAndCounted() throws {
    let items: [GoodnotesFixture.Item] = [.tombstone(z: 1), .tombstone(z: 2), .emptyStroke(z: 3), .stroke(color: white, start: node(1, 1), segments: [], z: 4)]
    let (doc, report) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)]))
    XCTAssertEqual(doc.pages[0].items.count, 1)
    XCTAssertEqual(report.pages[0].tombstones, 2)
    XCTAssertEqual(report.pages[0].emptyItems, 1)
    XCTAssertEqual(report.pages[0].strokes, 1)
  }

  func testAMovedItemIsDrawnAtItsPointsPlusItsOffset() throws {
    let items: [GoodnotesFixture.Item] = [
      .stroke(color: white, start: node(10, 10), segments: [(node(12, 12), node(14, 10))], z: 1, offset: GNPoint(1.5, 60)),
      .line(color: white, from: GNPoint(0, 0), to: GNPoint(10, 0), width: 2, z: 2, offset: GNPoint(0, 5)),
      .stroke(color: white, start: node(1, 1), segments: [], z: 3, offset: GNPoint(0, 2)),
    ]
    let (doc, _) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)]))
    guard case .stroke(let s) = doc.pages[0].items[0].content, case .line(let l) = doc.pages[0].items[1].content, case .stroke(let dot) = doc.pages[0].items[2].content else { return XCTFail() }
    XCTAssertEqual(s.start, node(11.5, 70))
    XCTAssertEqual(s.segments[0].control, node(13.5, 72))
    XCTAssertEqual(s.segments[0].end, node(15.5, 70))
    XCTAssertEqual(l.from, GNPoint(0, 5))
    XCTAssertEqual(l.to, GNPoint(10, 5))
    XCTAssertEqual(l.width, 2)
    XCTAssertEqual(dot.start, node(1, 3), "an offset with only a y")
  }

  func testPagesInTheTrashAreLeftOutUnlessKept() throws {
    let live = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [.stroke(color: white, start: node(1, 1), segments: [], z: 1)])
    let trashed = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [.tombstone(z: 1)], removed: true)
    let f = fixture([live, trashed])
    let (doc, report) = try read(f)
    XCTAssertEqual(doc.pages.count, 1)
    XCTAssertEqual(report.removedPages.count, 1)
    XCTAssertEqual(report.removedPages[0].tombstones, 1)
    let (kept, keptReport) = try read(f, keepRemoved: true)
    XCTAssertEqual(kept.pages.count, 2)
    XCTAssertTrue(keptReport.removedPages.isEmpty)
  }

  func testAPageTakenBackOutOfTheTrashIsKept() throws {
    // Review: the trash flag is a register (value 1 = removed); the page whose last removal record says 0 is live again.
    var restored = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [.stroke(color: white, start: node(1, 1), segments: [], z: 1)])
    restored.restored = true
    let trashed = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [], removed: true)
    let (doc, report) = try read(fixture([restored, trashed]))
    XCTAssertEqual(doc.pages.map { $0.id.uuidString }, [GoodnotesFixture.pageID(1)])
    XCTAssertEqual(doc.pages[0].items.count, 1, "its ink is there")
    XCTAssertEqual(report.removedPages.map { $0.pageID }, [GoodnotesFixture.pageID(2)])
  }

  func testAPageMovedInThePageListTakesItsNewPlace() throws {
    // Review: kind 55 records a page's new place (the owner's chem102 notes: its cover page moved to the front; the file's thumbnail is that cover). The last move wins.
    let first = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "b", items: [])
    let second = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "c", items: [])
    var cover = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(3), order: "d", items: [])
    cover.movedTo = ["bm", "-E46C"]
    var middle = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(4), order: "a", items: [])
    middle.movedTo = ["bz"]
    let (doc, report) = try read(fixture([first, second, cover, middle]))
    XCTAssertEqual(doc.pages.map { $0.id.uuidString }, [3, 1, 4, 2].map { GoodnotesFixture.pageID($0) })
    XCTAssertTrue(report.isClean, "\(report.unparsed)")
  }

  func testAPageWithTwoRecordsIsUnparsedNotDoubled() throws {
    let f = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: []), GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "b", items: [])])
    let (doc, report) = try read(f)
    XCTAssertEqual(doc.pages.count, 1)
    XCTAssertFalse(report.isClean)
    XCTAssertTrue(report.unparsed.contains { $0.contains("second record of a page") }, "\(report.unparsed)")
  }

  func testAPaperNamesThePageOfItsPDFByField5() throws {
    var second = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])
    second.paperFields = (3, 1)
    let f = fixture([second, GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [])])
    let (doc, report) = try read(f)
    XCTAssertTrue(report.isClean, "\(report.unparsed)")
    XCTAssertEqual(doc.pages.map { $0.background }.map { if case .pdf(_, let index) = $0 { return index } else { return -1 } }, [2, 0], "paper 3 of the PDF, paper 1 of the PDF")
  }

  func testAPaperWithAnotherField6IsUnparsed() throws {
    var other = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])
    other.paperFields = (1, 4)
    let (_, report) = try read(fixture([other, GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [])]))
    XCTAssertFalse(report.isClean, "a run on this file fails and writes nothing")
    XCTAssertEqual(report.unparsed.count, 1)
    XCTAssertTrue(report.unparsed[0].contains("field 6 = 4"), report.unparsed[0])
  }

  func testADocumentMadeFromAPDFNamesItsFilesInTheAttachmentIndex() throws {
    var first = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])
    first.paperFields = (1, 1)
    var second = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [])
    second.paperFields = (2, 1)
    let f = fixture([first, second])
    f.indexedAttachments = true
    let (doc, report) = try read(f)
    XCTAssertTrue(report.isClean, "\(report.unparsed) \(report.pageProblems)")
    XCTAssertEqual(doc.attachments.count, 1, "the PDF is found through the index")
    XCTAssertEqual(doc.pages.map { $0.background }.map { if case .pdf(_, let index) = $0 { return index } else { return -1 } }, [0, 1])
  }

  func testAMoveOffsetWithAnotherFieldIsUnparsed() throws {
    let items: [GoodnotesFixture.Item] = [.transformedStroke(z: 1), .stroke(color: white, start: node(1, 1), segments: [], z: 2)]
    let (doc, report) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)]))
    XCTAssertEqual(doc.pages[0].items.count, 1)
    XCTAssertEqual(report.pages[0].unparsed.count, 1)
    XCTAssertTrue(report.pages[0].unparsed[0].contains("field 6"), report.pages[0].unparsed[0])
  }

  func testPaperIsAPDFAttachmentOrAPlainColour() throws {
    let pdf = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])
    let plain = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [], size: GNPoint(800, 600), attachment: nil)
    let (doc, report) = try read(fixture([pdf, plain]))
    guard case .pdf(let id, let index) = doc.pages[0].background else { return XCTFail("PDF paper") }
    XCTAssertEqual(index, 0)
    XCTAssertEqual(doc.attachments[id]?.data.prefix(4), Data("%PDF".utf8))
    XCTAssertEqual(report.attachmentsUsed, 1)
    XCTAssertEqual(doc.pages[1].size, GNPoint(800, 600))
    guard case .plain(let c) = doc.pages[1].background else { return XCTFail("plain paper") }
    XCTAssertEqual(c, GNColor(0.1, 0.2, 0.3, 1), "the page's own colour")
  }

  func testWhatIsSkippedIsReportedWithAReason() throws {
    let (_, report) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])]))
    XCTAssertTrue(report.skippedKinds.contains { $0.kind == 10 && !$0.reason.isEmpty })
    XCTAssertTrue(report.skippedKinds.contains { $0.kind == 104 && $0.count == 1 })
    XCTAssertEqual(report.ignoredEntries.sorted(), ["document.info.pb", "schema.pb", "thumbnail.jpg"])
  }

  func testAnItemOfAnUnknownClassIsUnparsedNotDropped() throws {
    let items: [GoodnotesFixture.Item] = [.unknown(kind: 7, z: 1), .stroke(color: white, start: node(1, 1), segments: [], z: 2)]
    let (doc, report) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)]))
    XCTAssertFalse(report.isClean)
    XCTAssertEqual(report.pages[0].unparsed.count, 1)
    XCTAssertTrue(report.pages[0].unparsed[0].contains("class 7"))
    XCTAssertEqual(doc.pages[0].items.count, 1, "the rest of the page is still read")
  }

  func testAnUnknownEventKindIsUnparsed() throws {
    let f = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])])
    f.unknownEventKinds = [77]
    let (_, report) = try read(f)
    XCTAssertEqual(report.unparsed.count, 1)
    XCTAssertTrue(report.unparsed[0].contains("kind 77"))
    XCTAssertFalse(report.isClean)
  }

  func testBrokenFilesThrowNamedErrors() throws {
    var w = ZipWriter()
    w.add("hello.txt", [1])
    XCTAssertThrowsError(try GoodnotesReader().read(try ZipArchive(data: w.data()))) { XCTAssertEqual($0 as? GoodnotesReader.Failure, .notAGoodnotesFile("no index.events.pb")) }
    XCTAssertThrowsError(try read(fixture([]))) { XCTAssertEqual($0 as? GoodnotesReader.Failure, .noPages) }
  }

  /// A page whose note or paper is missing is imported with a stand-in (an empty page, plain paper) and reported, never a failure of the whole notebook.
  func testAPageWhoseNoteOrPaperIsMissingIsImportedEmptyAndReported() throws {
    let live = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [.stroke(color: white, start: node(1, 1), segments: [], z: 1)])
    let noNote = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [], omitNote: true)
    let (doc, report) = try read(fixture([live, noNote]))
    XCTAssertEqual(doc.pages.count, 2)
    XCTAssertEqual(doc.pages[0].items.count, 1)
    XCTAssertTrue(doc.pages[1].items.isEmpty)
    XCTAssertEqual(report.pageProblems.count, 1)
    XCTAssertTrue(report.pageProblems[0].contains("page 2"), report.pageProblems[0])
    XCTAssertFalse(report.isClean)
    let noPDF = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])])
    noPDF.attachments = [:]
    let (doc2, report2) = try read(noPDF)
    guard case .plain = doc2.pages[0].background else { return XCTFail("plain stand-in paper") }
    XCTAssertTrue(report2.pageProblems[0].contains("not in the file"), "\(report2.pageProblems)")
  }

  func testTheNoteOfAPageIsItsIdWithTheLastByteOneHigher() {
    XCTAssertEqual(GoodnotesReader.noteID(forPage: "A76CD312-B913-4EC0-B8B3-23009C7D0091"), "A76CD312-B913-4EC0-B8B3-23009C7D0092")
    XCTAssertEqual(GoodnotesReader.noteID(forPage: "A76CD312-B913-4EC0-B8B3-23009C7D00FF"), "A76CD312-B913-4EC0-B8B3-23009C7D0000")
    XCTAssertEqual(GoodnotesReader.noteIDCarrying(forPage: "A76CD312-B913-4EC0-B8B3-23009C7D00FF"), "A76CD312-B913-4EC0-B8B3-23009C7D0100", "the fallback carries")
    XCTAssertEqual(GoodnotesReader.noteIDCarrying(forPage: "A76CD312-B913-4EC0-B8B3-FFFFFFFFFFFF"), "A76CD312-B913-4EC0-B8B4-000000000000")
  }

  func testNoteLogNeverThrowsOnRecordsOutOfPattern() throws {
    // An odd count: the last record is a descriptor without its item.
    var d = ProtoWriter(); d.string(1, "A")
    let odd = NoteLog.read(ProtoWriter.delimited([[0x0A, 0x01, 0x41]]), noteID: "N", pageNumber: 1)
    XCTAssertTrue(odd.items.isEmpty)
    XCTAssertEqual(odd.unknown.map { $0.record.label }, ["descriptor without its item"])
    // The second record has no field 7 (record 1 here is the "record 99" of a real file).
    var wrong = ProtoWriter(); wrong.string(2, "x")
    let other = NoteLog.read(ProtoWriter.delimited([d.bytes, wrong.bytes]), noteID: "N", pageNumber: 3)
    XCTAssertEqual(other.unknown.count, 1)
    XCTAssertEqual(other.unknown[0].record.place, .page(number: 3, noteID: "N", recordIndex: 1))
    XCTAssertEqual(other.unknown[0].record.label, "note record with field 2")
    XCTAssertEqual(other.unknown[0].record.records.count, 2, "the descriptor and the record, whole")
    // A different id in the item.
    var inner = ProtoWriter(); inner.string(1, "B")
    var wrapper = ProtoWriter(); wrapper.bytes(7, inner.bytes)
    XCTAssertEqual(NoteLog.read(ProtoWriter.delimited([d.bytes, wrapper.bytes]), noteID: "N", pageNumber: 1).unknown.map { $0.record.label }, ["item with another id"])
    // Not length-prefixed at all.
    XCTAssertEqual(NoteLog.read([0xFF, 0xFF, 0xFF], noteID: "N", pageNumber: 1).unknown.map { $0.record.label }, ["note file"])
  }

  // MARK: Pictures and records that are not understood (the owner's cs348 notebook)

  func pictureFixture(_ items: [GoodnotesFixture.Item]) -> GoodnotesFixture {
    let f = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items), GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [])])
    f.attachments["00000000-0000-4000-8000-0000000000B1"] = GoodnotesFixture.makeJPEG(width: 40, height: 20)
    return f
  }

  let picture = "00000000-0000-4000-8000-0000000000B1"

  func testAPictureIsReadWithItsFrameAndItsFile() throws {
    let items: [GoodnotesFixture.Item] = [.stroke(color: white, start: node(1, 1), segments: [], z: 1), .picture(attachment: picture, topLeft: GNPoint(100, 200), size: GNPoint(400, 200), z: 3)]
    let (doc, report) = try read(pictureFixture(items))
    XCTAssertTrue(report.isClean, "\(report.unparsed)")
    XCTAssertEqual(report.pages[0].images, 1)
    let images = doc.pages[0].items.compactMap { item -> GNImage? in if case .image(let i) = item.content { return i } else { return nil } }
    XCTAssertEqual(images.count, 1)
    XCTAssertEqual(images[0].center, GNPoint(300, 300), "top-left plus half the size")
    XCTAssertEqual(images[0].size, GNPoint(400, 200))
    XCTAssertEqual(images[0].angle, 0)
    XCTAssertEqual(images[0].data.prefix(2), Data([0xFF, 0xD8]), "the JPEG itself")
    XCTAssertEqual(doc.pages[0].items.map { $0.z }, [1, 3], "the picture takes its place in the z-order")
  }

  func testAPictureWithAnUnknownFieldOrAMissingFileIsLeftOutNotDrawnWrong() throws {
    let turned: [GoodnotesFixture.Item] = [.turnedPicture(attachment: picture, topLeft: GNPoint(0, 0), size: GNPoint(40, 20), z: 1), .picture(attachment: "00000000-0000-4000-8000-0000000000FF", topLeft: GNPoint(0, 0), size: GNPoint(40, 20), z: 2)]
    let (doc, report) = try read(pictureFixture(turned))
    XCTAssertTrue(doc.pages[0].items.isEmpty)
    XCTAssertEqual(report.pages[0].unknown.map { $0.label }, ["picture", "picture"])
    XCTAssertTrue(report.pages[0].unknown[0].reason.contains("[7]") || report.pages[0].unknown[1].reason.contains("[7]"), "\(report.unparsed)")
  }

  func testRecordsOfOtherKindsAreLeftOutWithTheirBytesAndTheRestOfThePageIsRead() throws {
    let items: [GoodnotesFixture.Item] = [
      .stroke(color: white, start: node(1, 1), segments: [], z: 1), .otherObject(field: 99), .otherObject(field: 99), .otherObject(field: 12), .garbage, .strayDescriptor,
      .unknown(kind: 7, z: 5), .stroke(color: white, start: node(2, 2), segments: [], z: 6),
    ]
    let (doc, report) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items), GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [])]))
    XCTAssertEqual(doc.pages.count, 2)
    XCTAssertEqual(doc.pages[0].items.count, 2, "both strokes are imported")
    let labels = report.pages[0].unknown.map { $0.label }.sorted()
    XCTAssertEqual(labels, ["descriptor without its item", "item class 7", "note record that is not a message", "note record with field 12", "note record with field 99", "note record with field 99"])
    XCTAssertTrue(report.pages[0].unknown.allSatisfy { !$0.records.isEmpty && $0.byteCount > 0 }, "every one keeps its bytes")
    XCTAssertEqual(report.pages[0].unknown.count, 6)
    let groups = report.leftOutGroups.filter { $0.page == 1 }
    XCTAssertEqual(groups.map { $0.count }.reduce(0, +), 6)
    XCTAssertTrue(report.leftOutSentences.contains { $0.hasPrefix("page 1: 6 records left out (") }, "\(report.leftOutSentences)")
    XCTAssertTrue(report.pages[1].unknown.isEmpty)
    XCTAssertFalse(report.isClean)
  }

  func testTheTreeOfAnUnknownRecordIsReadable() throws {
    let (_, report) = try read(fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [.otherObject(field: 99)])]))
    let record = try XCTUnwrap(report.pages[0].unknown.first)
    let text = ProtoDump.text(record.records[1]).joined(separator: "\n")
    XCTAssertTrue(text.contains("99 message"), text)
    XCTAssertTrue(text.contains("str \"something else\""), text)
  }
}
