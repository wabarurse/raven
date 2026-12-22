import XCTest
@testable import GoodnotesDecoder
import GoodnotesFixtures

/// What the owner's real files use and the first decoder did not read (found by a dry run over 412 notebooks): every case here is a synthetic page built the way the
/// real records are written, never a piece of anyone's notes.
private extension Array where Element == UInt8 { var asData: Data { Data(self) } }

final class OwnerFileKindsTests: XCTestCase {
  let ink = GNColor(0.2, 0.2, 0.2, 1)
  func node(_ x: Float, _ y: Float, _ r: Float = 1) -> GNNode { GNNode(x: x, y: y, r: r) }

  func read(_ items: [GoodnotesFixture.Item], configure: (GoodnotesFixture) -> Void = { _ in }) throws -> (GNDocument, DecodeReport) {
    let f = GoodnotesFixture()
    f.pages = [GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)]
    f.attachments["00000000-0000-4000-8000-0000000000B1"] = GoodnotesFixture.makeJPEG(width: 40, height: 30)
    configure(f)
    return try GoodnotesReader().read(try ZipArchive(data: f.data()))
  }

  func contents(_ doc: GNDocument) -> [GNContent] { doc.pages[0].items.map { $0.content } }

  func testStrokesWithPenDataReadTheirCentreLineAndTheExtrasAreNotCoordinates() throws {
    let (doc, report) = try read([.tiltStroke(color: ink, start: node(195.3, 356.1, 0.17), segments: [(node(195.5, 355.6, 0.22), node(196.7, 355.4, 0.27)), (node(197.9, 355.2, 0.33), node(198.3, 355.5, 0.35))], z: 1)])
    XCTAssertTrue(report.isClean, "\(report.pages[0].unparsed)")
    guard case .stroke(let s)? = contents(doc).first else { return XCTFail("a stroke") }
    XCTAssertEqual(s.start, node(195.3, 356.1, 0.17))
    XCTAssertEqual(s.segments.map { $0.end }, [node(196.7, 355.4, 0.27), node(198.3, 355.5, 0.35)])
    XCTAssertEqual(s.segments[1].control, node(197.9, 355.2, 0.33))
  }

  func testAClassFourStrokeMixesRadiusPiecesAndPenWidthPiecesAndEachMoveToIsAPieceOfItsOwn() throws {
    // commands 2, 3 (radii in the floats), then 0, 1, 1 (the header's diameter 1.3): the owner's "a3 scrap" layout.
    let (doc, report) = try read([.pathStroke(color: ink, diameter: 1.3, commands: [2, 3, 0, 1, 1], move: [813.5, 273.8, 1.2, 820.4, 273.8], quads: [816.8, 273.8, 820.0, 273.8, 0.8, 1.2, 824.2, 273.8, 827.9, 273.8, 831.6, 273.8, 835.3, 273.8], z: 1)])
    XCTAssertTrue(report.isClean, "\(report.pages[0].unparsed)")
    let strokes = contents(doc).compactMap { c -> GNStroke? in if case .stroke(let s) = c { return s } else { return nil } }
    XCTAssertEqual(strokes.count, 2)
    XCTAssertEqual(strokes[0].start, node(813.5, 273.8, 1.2))
    XCTAssertEqual(strokes[0].segments[0].control, node(816.8, 273.8, 0.8))
    XCTAssertEqual(strokes[0].segments[0].end, node(820.0, 273.8, 1.2))
    XCTAssertEqual(strokes[1].start, node(820.4, 273.8, 0.65), "the header's diameter is 1.3: radius 0.65")
    XCTAssertEqual(strokes[1].segments.count, 2)
    XCTAssertEqual(strokes[1].segments[1].end, node(835.3, 273.8, 0.65))
    XCTAssertEqual(report.pages[0].strokes, 2)
  }

  func testAClassFourStrokeWithNoRadiusAndNoPenWidthIsLeftOutNotGuessed() throws {
    let (doc, report) = try read([.pathStroke(color: ink, diameter: -1, commands: [0, 1], move: [1, 1], quads: [2, 2, 3, 3], z: 1)])
    XCTAssertTrue(contents(doc).isEmpty)
    XCTAssertEqual(report.pages[0].unknown.count, 1)
    XCTAssertTrue(report.pages[0].unparsed[0].contains("without a radius"), report.pages[0].unparsed[0])
  }

  func testAHighlighterIsStrokesAtItsWidthWithItsAlpha() throws {
    let yellow = GNColor(0.4, 0.71, 0.95, 0.5)
    let (doc, report) = try read([.highlighter(color: yellow, diameter: 20, commands: [0, 1, 1], points: [20.6, 18.5], quads: [25.3, 18.5, 30.1, 18.5, 34.8, 18.5, 39.6, 18.5], z: 1)])
    XCTAssertTrue(report.isClean, "\(report.pages[0].unparsed)")
    guard case .stroke(let s)? = contents(doc).first else { return XCTFail("a stroke") }
    XCTAssertEqual(s.color, yellow)
    XCTAssertEqual(s.start, node(20.6, 18.5, 10))
    XCTAssertEqual(s.segments.map { $0.end }, [node(30.1, 18.5, 10), node(39.6, 18.5, 10)])
  }

  func testAPolylineARectangleAndACircleAreReadAndAnUnknownShapeIsLeftOut() throws {
    let (doc, report) = try read([
      .polyline(color: ink, points: [GNPoint(665, 598), GNPoint(665, 998), GNPoint(1022, 998), GNPoint(1022, 598), GNPoint(665, 598)], width: 1.3, z: 1),
      .rectangle(color: ink, center: GNPoint(100, 200), size: GNPoint(60, 40), width: 1.3, z: 2),
      .circle(color: ink, center: GNPoint(885, 425), radii: GNPoint(60, 60), angle: -0.0156, width: 1.3, z: 3),
      .otherShape(field: 7, z: 4),
    ])
    XCTAssertEqual(report.pages[0].shapes, 3)
    guard case .polyline(let p) = contents(doc)[0], case .polyline(let r) = contents(doc)[1], case .ellipse(let e) = contents(doc)[2] else { return XCTFail("\(contents(doc))") }
    XCTAssertEqual(p.points.count, 5)
    XCTAssertEqual(r.points, [GNPoint(70, 180), GNPoint(130, 180), GNPoint(130, 220), GNPoint(70, 220), GNPoint(70, 180)], "a rectangle is its centre and size: a closed outline")
    XCTAssertEqual(e.center, GNPoint(885, 425))
    XCTAssertEqual(e.radii, GNPoint(60, 60))
    XCTAssertEqual(report.pages[0].unknown.count, 1)
    XCTAssertTrue(report.pages[0].unparsed[0].contains("not a line, rectangle or circle"), report.pages[0].unparsed[0])
  }

  func testWhatIsUnknownOnATrashedPageIsNotWhatTheNotebookLost() throws {
    let f = GoodnotesFixture()
    f.pages = [GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [.stroke(color: ink, start: node(1, 1), segments: [], z: 1)]),
               GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [.unknown(kind: 9, z: 1)], removed: true)]
    let (doc, report) = try GoodnotesReader().read(try ZipArchive(data: f.data()))
    XCTAssertEqual(doc.pages.count, 1)
    XCTAssertTrue(report.allUnknown.isEmpty)
    XCTAssertTrue(report.isClean)
    XCTAssertEqual(report.removedPages.count, 1)
  }

  func testAnErasedShapeAndAnErasedHighlighterAreNotContent() throws {
    let (doc, report) = try read([.tombstone(z: 1)])
    XCTAssertTrue(contents(doc).isEmpty)
    XCTAssertTrue(report.isClean)
  }

  /// A picture that was edited has a descriptor with extra fields, field 7 of it an id. The reader used to take that descriptor for an item and lose the picture AND the
  /// item that came after it (every later pair was read one record off).
  func testAPictureWithAnEditedDescriptorIsReadAndTheItemAfterItIsNotLost() throws {
    let att = "00000000-0000-4000-8000-0000000000B1"
    let (doc, report) = try read([
      .editedPicture(attachment: att, topLeft: GNPoint(100, 100), size: GNPoint(200, 150), z: 1),
      .stroke(color: ink, start: node(10, 10), segments: [(node(20, 20), node(30, 10))], z: 2),
      .stroke(color: ink, start: node(50, 50), segments: [], z: 3),
    ])
    XCTAssertTrue(report.isClean, "\(report.pages[0].unparsed)")
    XCTAssertEqual(report.pages[0].images, 1)
    XCTAssertEqual(report.pages[0].strokes, 2, "the strokes after the picture are read")
    guard case .image(let image)? = contents(doc).first else { return XCTFail("the picture") }
    XCTAssertEqual(image.center, GNPoint(200, 175))
    XCTAssertEqual(image.size, GNPoint(200, 150))
    XCTAssertEqual(image.angle, 0)
  }

  /// 129 pictures in the owner's files name a current file (field 4) that the export does not hold; their descriptor's field 7 names one that it does, in the frame's proportion.
  func testAnEditedPicturesStoredFileIsUsedWhenItsCurrentFileIsNotInTheExport() throws {
    let stored = "A0308511-4409-500A-8254-312AB5DDF5B6"
    let (doc, report) = try read([.editedPicture(attachment: "00000000-0000-4000-8000-0000000000FF", topLeft: GNPoint(100, 100), size: GNPoint(200, 150), z: 1)]) {
      $0.attachments[stored] = GoodnotesFixture.makeJPEG(width: 40, height: 30)
    }
    XCTAssertTrue(report.isClean, "\(report.pages[0].unparsed)")
    guard case .image(let image)? = contents(doc).first else { return XCTFail("the picture") }
    XCTAssertEqual(image.data, GoodnotesFixture.makeJPEG(width: 40, height: 30).asData)
  }

  func testAPictureWithNoFileAnywhereIsLeftOutByName() throws {
    let (doc, report) = try read([.editedPicture(attachment: "00000000-0000-4000-8000-0000000000FF", topLeft: GNPoint(100, 100), size: GNPoint(200, 150), z: 1)])
    XCTAssertTrue(contents(doc).isEmpty)
    XCTAssertTrue(report.pages[0].unparsed[0].contains("is not in the file"), report.pages[0].unparsed[0])
  }

  func testARotatedPictureKeepsItsSizeBeforeTheTurnAndItsTurn() throws {
    let att = "00000000-0000-4000-8000-0000000000B1"
    let (doc, report) = try read([.rotatedPicture(attachment: att, center: GNPoint(444.2, 520.3), size: GNPoint(22.66, 63.61), angle: 3 * .pi / 2, z: 1)])
    XCTAssertTrue(report.isClean, "\(report.pages[0].unparsed)")
    guard case .image(let image)? = contents(doc).first else { return XCTFail("the picture") }
    XCTAssertEqual(image.size.x, 22.66, accuracy: 0.01)
    XCTAssertEqual(image.size.y, 63.61, accuracy: 0.01)
    XCTAssertEqual(image.angle, 3 * .pi / 2, accuracy: 1e-5)
    XCTAssertEqual(image.center.x, 444.2, accuracy: 0.01)
  }

  func testAPictureWhoseField7IsNotAnIdIsStillLeftOut() throws {
    let att = "00000000-0000-4000-8000-0000000000B1"
    let (doc, report) = try read([.turnedPicture(attachment: att, topLeft: GNPoint(10, 10), size: GNPoint(50, 40), z: 1)])
    XCTAssertTrue(contents(doc).isEmpty)
    XCTAssertTrue(report.pages[0].unparsed[0].contains("field 7 is not an id"), report.pages[0].unparsed[0])
  }

  func testATextBoxIsLeftOutWithItsWordsInTheReport() throws {
    let rtf = "{\\rtf1\\ansi\\ansicpg1252\\cocoartf2761{\\fonttbl\\f0\\fswiss Helvetica;}{\\colortbl;\\red255\\green255\\blue255;}\\pard\\f0\\fs20 Use \\'93splay\\'94 trees\\par second line\\u8211 -}"
    let (doc, report) = try read([.textBox(center: GNPoint(700, 200), size: GNPoint(45, 52), rtf: rtf), .stroke(color: ink, start: node(1, 1), segments: [], z: 2)])
    XCTAssertEqual(report.pages[0].strokes, 1, "the item after a text box is read")
    XCTAssertEqual(contents(doc).count, 1)
    XCTAssertEqual(report.pages[0].unknown.count, 1)
    let record = report.pages[0].unknown[0]
    XCTAssertEqual(record.label, "text box")
    XCTAssertTrue(record.reason.contains("\"Use \u{201C}splay\u{201D} trees\nsecond line\u{2013}\""), record.reason)
  }

  func testOutlinesAndBookkeepingAreSkippedWithAReasonAndOnlyWhatIsUnknownIsLeftOut() throws {
    // Kind 55 is not bookkeeping: it is a page's move in the page list (read, testAPageMovedInThePageListTakesItsNewPlace).
    let (_, report) = try read([]) { $0.unknownEventKinds = [62, 65, 33, 34, 57, 59, 106, 140, 77] }
    XCTAssertEqual(report.skippedKinds.map { $0.kind }.filter { [62, 65, 33, 34, 57, 59, 106, 140].contains($0) }.count, 8)
    XCTAssertTrue(report.skippedKinds.allSatisfy { !$0.reason.isEmpty })
    XCTAssertEqual(report.unparsed.count, 1, "only kind 77 is unknown: \(report.unparsed)")
    XCTAssertTrue(report.unparsed[0].contains("event kind 77"))
  }
}
