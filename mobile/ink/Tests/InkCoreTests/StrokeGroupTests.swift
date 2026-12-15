import XCTest
@testable import InkCore

/// Pieces cut from one stroke share its group (and so its union token on the GPU); the group is kept in the notebook file in an
/// extension of the page payload that a reader without it skips.
final class StrokeGroupTests: XCTestCase {
  func node(_ x: Float, _ y: Float) -> StrokeNode { StrokeNode(x: x, y: y, r: 1) }

  func testAStrokeIsItsOwnGroupAndAPieceKeepsTheOriginalsGroup() {
    let original = Stroke(id: StrokeID(7), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(0, 0), to: node(40, 0)))
    XCTAssertEqual(original.group, original.id)
    let piece = original.piece(id: StrokeID(8), nodes: Array(original.nodes[0...2]))
    XCTAssertEqual(piece.group, StrokeID(7))
    XCTAssertEqual(piece.color, original.color)
    let pieceOfPiece = piece.piece(id: StrokeID(9), nodes: Array(piece.nodes[0...2]))
    XCTAssertEqual(pieceOfPiece.group, StrokeID(7), "a piece of a piece is still of the first stroke")
  }

  func testTheEraserGivesItsPiecesTheOriginalsGroup() throws {
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let id = PageID()
    let original = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(x: 10, y: 50, r: 2), to: StrokeNode(x: 90, y: 50, r: 2)))
    store.append(original, to: id)
    let frame = Rect(x: 0, y: 0, width: 100, height: 100)
    let pages = Document(pages: [Page(id: id, size: Vec2(100, 100), paper: PaperTemplate.blank.makePaper())])
    var environment = ToolEnvironment(store: store, commands: commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink.group.test")!), layout: { NotebookLayout(document: pages) }, camera: { _ in Camera(centre: frame.mid + Vec2(0, 20), zoom: 1, viewport: Vec2(100, 100)) })
    environment.eraser = EraserConfigurationStore(defaults: UserDefaults(suiteName: "ink.group.test")!)
    let eraser = EraserTool(environment)
    let layout = NotebookLayout(document: pages)
    let origin = layout.frames[0].rect.origin
    func view(_ x: Double, _ y: Double) -> Vec2 { Vec2(x, y) + origin - environment.camera(0).centre + Vec2(50, 50) }
    eraser.stylusBegan(StylusBatch(kind: .pencil, samples: [ViewSample(position: view(50, 50), time: 1)]))
    eraser.stylusEnded(StylusBatch(kind: .pencil, samples: [ViewSample(position: view(52, 50), time: 1.02)]))
    let after = try XCTUnwrap(store.strokes(on: id)).strokes
    XCTAssertGreaterThanOrEqual(after.count, 2, "the stroke was cut in two")
    for piece in after { XCTAssertEqual(piece.group, original.id) }
    XCTAssertTrue(after.allSatisfy { $0.id != original.id })
  }

  func testTheGroupSurvivesTheFile() throws {
    let doc = Document(pageCount: 1)
    let store = StrokeStore()
    let a = Stroke(id: StrokeID(10), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(0, 0), to: node(30, 0)))
    let pieces = [a.piece(id: StrokeID(11), nodes: Array(a.nodes[0...2])), a.piece(id: StrokeID(12), nodes: Array(a.nodes[2...]))]
    let plain = Stroke(id: StrokeID(13), color: InkColor(hex: 0x00FF00), nodes: [node(5, 5)])
    store.append(contentsOf: pieces + [plain], to: doc.pages[0].id)
    let back = try NotebookArchive.decode(NotebookArchive.encode(document: doc, strokes: store))
    let list = try XCTUnwrap(back.strokes[doc.pages[0].id])
    XCTAssertEqual(list.map { $0.group.raw }, [10, 10, 13])
    XCTAssertEqual(list, pieces + [plain])
  }

  func testAFileWithoutTheExtensionReadsEveryStrokeAsItsOwnGroup() throws {
    let doc = Document(pageCount: 1)
    let store = StrokeStore()
    store.append(Stroke(id: StrokeID(3), color: InkColor(hex: 0xFFFFFF), nodes: [node(1, 1)]), to: doc.pages[0].id)
    let data = NotebookArchive.encode(document: doc, strokes: store)
    let back = try NotebookArchive.decode(data)
    XCTAssertEqual(back.strokes[doc.pages[0].id]?.first?.group, StrokeID(3))
    // The page payload ends where the columns end: a file made before the extension is exactly this.
    let payload = NotebookArchive.encodePage(doc.pages[0], strokes: store.strokes(on: doc.pages[0].id)!.strokes)
    var reader = ByteReader(payload)
    let (_, strokes) = try NotebookArchive.decodePage(&reader)
    XCTAssertEqual(reader.remaining, 0)
    XCTAssertEqual(strokes.first?.group, StrokeID(3))
  }

  func testAGroupIndexPastTheStrokesIsCorrupt() throws {
    let doc = Document(pageCount: 1)
    let store = StrokeStore()
    let a = Stroke(id: StrokeID(10), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(0, 0), to: node(30, 0)))
    store.append(contentsOf: [a, a.piece(id: StrokeID(11), nodes: Array(a.nodes[0...2]))], to: doc.pages[0].id)
    var payload = NotebookArchive.encodePage(doc.pages[0], strokes: store.strokes(on: doc.pages[0].id)!.strokes)
    // The last four bytes: tag 1, one entry, index delta 1, zigzag group delta. Make the index 9, past the two strokes.
    XCTAssertEqual(payload[payload.count - 4], 1)
    payload[payload.count - 2] = 9
    var reader = ByteReader(payload)
    XCTAssertThrowsError(try NotebookArchive.decodePage(&reader))
  }
}
