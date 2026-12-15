import XCTest
import simd
@testable import InkCore

/// A PDF page is a page for the tools: the pen draws on it, the eraser cuts only the ink and never the PDF (the PDF is the page's background,
/// not an item), the lasso selects ink on it and nothing else, and a selection moves between PDF pages and ordinary ones.
final class PDFToolTests: XCTestCase {
  final class CameraBox { var camera: Camera
    init(_ c: Camera) { camera = c } }

  struct Rig {
    let document: Document
    let layout: NotebookLayout
    let store: StrokeStore
    let commands: CommandStack
    let cursor: ToolCursor
    let controller: SelectionController
    let tools: ToolController
    var first: PageFrame { layout.frames[0] }
    var queued: LassoQueue
  }

  final class LassoQueue { var work: [() -> Void] = []
    func run() { let w = work; work.removeAll(); w.forEach { $0() } } }

  func asset(_ n: UInt8 = 1) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  /// Page 1 and 2 are PDF pages (a Letter one and an A4 landscape one), page 3 an ordinary page.
  func makeRig(tool: ToolID) -> (Rig, CameraBox) {
    let document = Document(pages: [
      Page(size: Vec2(612, 792), background: .pdf(PDFPageRef(asset: asset(), index: 0))),
      Page(size: Vec2(842, 595), background: .pdf(PDFPageRef(asset: asset(), index: 1))),
      Page(),
    ])
    let layout = NotebookLayout(document: document)
    let box = CameraBox(Camera(centre: Vec2(421, 700), zoom: 0.8, viewport: Vec2(834, 1194)))
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let cursor = ToolCursor()
    let controller = SelectionController(store: store, commands: commands, layout: { layout }, clipboard: MemoryClipboard())
    let queued = LassoQueue()
    controller.schedule = { queued.work.append($0) }
    let eraser = EraserConfigurationStore()
    eraser.configuration = EraserConfiguration(size: 20, mode: .precise)
    let environment = ToolEnvironment(
      store: store, commands: commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-pdf-tools-\(UUID().uuidString)")!),
      layout: { layout }, camera: { _ in box.camera }, eraser: eraser, cursor: cursor, selection: controller)
    let tools = ToolController(tools: ToolFactory.makeTools(environment), initial: tool)
    return (Rig(document: document, layout: layout, store: store, commands: commands, cursor: cursor, controller: controller, tools: tools, queued: queued), box)
  }

  func view(_ rig: Rig, _ box: CameraBox, _ p: Vec2, page: Int = 0) -> Vec2 { box.camera.viewPoint(fromNotebook: rig.layout.frames[page].rect.origin + p) }

  func sample(_ rig: Rig, _ box: CameraBox, _ p: Vec2, t: TimeInterval, page: Int = 0) -> ViewSample {
    ViewSample(position: view(rig, box, p, page: page), time: t, force: 0.3, hasForce: true)
  }

  func node(_ x: Double, _ y: Double, _ r: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  /// Five horizontal lines on page 1, 40 units apart from y = 100.
  @discardableResult
  func fill(_ rig: Rig) -> [Stroke] {
    let made = (0..<5).map { k in
      Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(50, 100 + Double(k) * 40, 1), to: node(450, 100 + Double(k) * 40, 1)))
    }
    rig.store.append(contentsOf: made, to: rig.document.pages[0].id)
    return made
  }

  func ink(_ rig: Rig, page: Int = 0) -> [Stroke] { rig.store.strokes(on: rig.document.pages[page].id)?.strokes ?? [] }

  // MARK: The eraser

  func testTheEraserCutsTheInkOnAPDFPageAndTheBackgroundIsUntouched() {
    let (rig, box) = makeRig(tool: .eraser)
    let lines = fill(rig)
    let pagesBefore = rig.document.pages
    let tool = rig.tools.active
    tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100), t: 100)]))
    tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 330), t: 100.01)]))
    tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 330), t: 100.02)]))
    XCTAssertEqual(ink(rig).count, lines.count * 2, "every line the path crossed is in two pieces")
    XCTAssertEqual(rig.document.pages, pagesBefore, "the PDF page is as it was: same background, same size, same id")
    XCTAssertEqual(rig.document.pages[0].background.pdfPage, PDFPageRef(asset: asset(), index: 0))
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertTrue(rig.commands.undo())
    XCTAssertEqual(ink(rig), lines, "undo gives the ink back exactly")
    XCTAssertEqual(rig.document.pages, pagesBefore)
  }

  func testAnEraserSweptOverAPDFPageWithNoInkChangesNothingAndMakesNoUndoStep() {
    let (rig, box) = makeRig(tool: .eraser)
    let pagesBefore = rig.document.pages
    let tool = rig.tools.active
    tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(50, 50), t: 100)]))
    for k in 1...20 {
      tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(50 + Double(k) * 25, 50 + Double(k) * 30), t: 100 + Double(k) * 0.01)]))
    }
    tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(550, 650), t: 101)]))
    XCTAssertEqual(rig.commands.undoCount, 0, "there was nothing to erase: the PDF is not erasable")
    XCTAssertEqual(rig.document.pages, pagesBefore)
    XCTAssertTrue(ink(rig).isEmpty)
  }

  // MARK: The lasso

  func drawLoop(_ rig: Rig, _ box: CameraBox, around corners: [Vec2], page: Int = 0, at t0: TimeInterval = 10) {
    var points: [Vec2] = []
    for i in 0..<corners.count {
      let a = corners[i], b = corners[(i + 1) % corners.count]
      for k in 0..<12 { points.append(a + (b - a) * (Double(k) / 12)) }
    }
    let tool = rig.tools.active
    var time = t0
    tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, points[0], t: time, page: page)]))
    for p in points.dropFirst() {
      time += 0.01
      tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, p, t: time, page: page)]))
    }
    tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, points[0], t: time + 0.01, page: page)]))
  }

  func testALoopOverAPDFPageSelectsTheInkInsideAndNothingElse() {
    let (rig, box) = makeRig(tool: .lasso)
    let lines = fill(rig)
    drawLoop(rig, box, around: [Vec2(30, 80), Vec2(470, 80), Vec2(470, 190), Vec2(30, 190)])
    XCTAssertEqual(Set(rig.controller.selection?.strokeSets.first?.strokes.map { $0.id } ?? []), [lines[0].id, lines[1].id, lines[2].id])
    XCTAssertEqual(rig.controller.selection?.imageSets.flatMap { $0.images }.count ?? 0, 0, "the PDF is not an item of the selection")
  }

  func testALoopOrATapOverPDFThatHasNoInkSelectsNothing() {
    let (rig, box) = makeRig(tool: .lasso)
    drawLoop(rig, box, around: [Vec2(30, 80), Vec2(570, 80), Vec2(570, 700), Vec2(30, 700)])
    XCTAssertNil(rig.controller.selection, "a loop round a whole PDF page with no ink picks up no page")
    let tool = rig.tools.active
    tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(300, 400), t: 30)]))
    tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(300, 400), t: 30.02)]))
    XCTAssertNil(rig.controller.selection, "and a tap on it selects nothing")
    XCTAssertEqual(rig.commands.undoCount, 0)
  }

  func testSelectedInkMovesFromAPDFPageToAnotherPDFPageAndTheBackgroundsStay() {
    let (rig, box) = makeRig(tool: .lasso)
    let lines = fill(rig)
    drawLoop(rig, box, around: [Vec2(30, 80), Vec2(470, 80), Vec2(470, 190), Vec2(30, 190)])
    let pagesBefore = rig.document.pages
    // Grab the selection (inside its box) and drop it on page 2: its page-1 origin is (0, 20) in the notebook; page 2 is below it.
    let tool = rig.tools.active
    let from = Vec2(250, 108)
    let target = rig.layout.frames[1].rect.origin + Vec2(200, 150)
    let start = rig.first.rect.origin + from
    tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, from, t: 20)]))
    let steps = 30
    for k in 1...steps {
      let at = start + (target - start) * (Double(k) / Double(steps))
      tool.stylusMoved(StylusBatch(kind: .finger, samples: [ViewSample(position: box.camera.viewPoint(fromNotebook: at), time: 20 + Double(k) * 0.01)]))
    }
    tool.stylusEnded(StylusBatch(kind: .finger, samples: [ViewSample(position: box.camera.viewPoint(fromNotebook: target), time: 21)]))
    rig.queued.run()
    XCTAssertEqual(ink(rig, page: 1).count, 3, "the three lines are on the second PDF page now")
    XCTAssertEqual(ink(rig, page: 0).count, 2)
    XCTAssertEqual(Set(ink(rig, page: 0).map { $0.id }), [lines[3].id, lines[4].id])
    XCTAssertEqual(rig.document.pages, pagesBefore, "no page changed: ink moved, backgrounds did not")
    XCTAssertTrue(rig.commands.undo())
    XCTAssertEqual(ink(rig, page: 0).count, 5)
    XCTAssertEqual(ink(rig, page: 1).count, 0)
  }
}
