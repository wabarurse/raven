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

  func testAPageWithTwoRecordsIsUnparsedNotDoubled() throws {
    let f = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: []), GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "b", items: [])])
    let (doc, report) = try read(f)
    XCTAssertEqual(doc.pages.count, 1)
    XCTAssertFalse(report.isClean)
    XCTAssertTrue(report.unparsed.contains { $0.contains("more than one record") }, "\(report.unparsed)")
  }

  func testAPaperThatMayNameAnotherPDFPageIsUnparsed() throws {
    var other = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])
    other.paperFields = (3, 1)
    let f = fixture([other, GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [])])
    let (_, report) = try read(f)
    XCTAssertFalse(report.isClean, "a run on this file fails and writes nothing")
    XCTAssertEqual(report.unparsed.count, 1)
    XCTAssertTrue(report.unparsed[0].contains("fields 5/6 = 3/1"), report.unparsed[0])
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
    let noNote = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [], omitNote: true)])
    XCTAssertThrowsError(try read(noNote)) { error in
      guard case .missingNote(let page, _)? = error as? GoodnotesReader.Failure else { return XCTFail("\(error)") }
      XCTAssertEqual(page, GoodnotesFixture.pageID(1))
    }
    XCTAssertThrowsError(try read(fixture([]))) { XCTAssertEqual($0 as? GoodnotesReader.Failure, .noPages) }
    let noPDF = fixture([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])])
    noPDF.attachments = [:]
    XCTAssertThrowsError(try read(noPDF)) { error in
      guard case .missingAttachment? = error as? GoodnotesReader.Failure else { return XCTFail("\(error)") }
    }
  }

  func testTheNoteOfAPageIsItsIdWithTheLastByteOneHigher() {
    XCTAssertEqual(GoodnotesReader.noteID(forPage: "A76CD312-B913-4EC0-B8B3-23009C7D0091"), "A76CD312-B913-4EC0-B8B3-23009C7D0092")
    XCTAssertEqual(GoodnotesReader.noteID(forPage: "A76CD312-B913-4EC0-B8B3-23009C7D00FF"), "A76CD312-B913-4EC0-B8B3-23009C7D0000")
    XCTAssertEqual(GoodnotesReader.noteIDCarrying(forPage: "A76CD312-B913-4EC0-B8B3-23009C7D00FF"), "A76CD312-B913-4EC0-B8B3-23009C7D0100", "the fallback carries")
    XCTAssertEqual(GoodnotesReader.noteIDCarrying(forPage: "A76CD312-B913-4EC0-B8B3-FFFFFFFFFFFF"), "A76CD312-B913-4EC0-B8B4-000000000000")
  }

  func testNoteLogRejectsRecordsOutOfPattern() throws {
    XCTAssertThrowsError(try NoteLog.items(in: ProtoWriter.delimited([[0x0A, 0x01, 0x41]]))) { XCTAssertEqual($0 as? NoteLog.Failure, .oddRecordCount(1)) }
    var d = ProtoWriter(); d.string(1, "A")
    var wrong = ProtoWriter(); wrong.string(2, "x")
    XCTAssertThrowsError(try NoteLog.items(in: ProtoWriter.delimited([d.bytes, wrong.bytes]))) { XCTAssertEqual($0 as? NoteLog.Failure, .notAnItem(index: 1)) }
    var inner = ProtoWriter(); inner.string(1, "B")
    var wrapper = ProtoWriter(); wrapper.bytes(7, inner.bytes)
    XCTAssertThrowsError(try NoteLog.items(in: ProtoWriter.delimited([d.bytes, wrapper.bytes]))) { XCTAssertEqual($0 as? NoteLog.Failure, .idMismatch(index: 0)) }
  }
}
