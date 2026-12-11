import XCTest
import simd
@testable import InkCore

/// The lasso tool over a scripted camera and the real controller: loops, taps, grabbing a selection with the Pencil or a finger, the
/// slop, resize and rotate by handles, a second finger, switching tools, the arbiter's claim.
final class LassoToolTests: XCTestCase {
  final class CameraBox { var camera: Camera
    init(_ c: Camera) { camera = c } }

  struct Rig {
    let document: Document
    let layout: NotebookLayout
    let store: StrokeStore
    let commands: CommandStack
    let cursor: ToolCursor
    let controller: SelectionController
    let tool: LassoTool
    let tools: ToolController
    let clipboard: MemoryClipboard
    var first: PageFrame { layout.frames[0] }
    var queued: Queued
  }

  final class Queued { var work: [() -> Void] = []
    func run() { let w = work; work.removeAll(); w.forEach { $0() } } }

  func makeRig(zoom: Double = 1.4) -> (Rig, CameraBox) {
    let document = Document(pageCount: 2)
    let layout = NotebookLayout(document: document)
    let box = CameraBox(Camera(centre: Vec2(306, 440), zoom: zoom, viewport: Vec2(834, 1194)))
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let cursor = ToolCursor()
    let clipboard = MemoryClipboard()
    let controller = SelectionController(store: store, commands: commands, layout: { layout }, clipboard: clipboard)
    let queued = Queued()
    controller.schedule = { queued.work.append($0) }
    let environment = ToolEnvironment(
      store: store, commands: commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-lasso-\(UUID().uuidString)")!),
      layout: { layout }, camera: { _ in box.camera }, cursor: cursor, selection: controller)
    let tools = ToolController(tools: ToolFactory.makeTools(environment), initial: .lasso)
    let tool = tools.active as! LassoTool
    return (Rig(document: document, layout: layout, store: store, commands: commands, cursor: cursor, controller: controller, tool: tool, tools: tools, clipboard: clipboard, queued: queued), box)
  }

  func view(_ rig: Rig, _ box: CameraBox, _ p: Vec2) -> Vec2 { box.camera.viewPoint(fromNotebook: rig.first.rect.origin + p) }

  func sample(_ rig: Rig, _ box: CameraBox, _ p: Vec2, t: TimeInterval) -> ViewSample { ViewSample(position: view(rig, box, p), time: t) }

  /// Strokes in a 4 x 3 grid, 100 units apart, from (100, 100).
  @discardableResult
  func fill(_ rig: Rig) -> [Stroke] {
    var made: [Stroke] = []
    for row in 0..<3 {
      for column in 0..<4 {
        let x = 100 + Double(column) * 100, y = 100 + Double(row) * 100
        made.append(Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(x: Float(x), y: Float(y), r: 1.5), to: StrokeNode(x: Float(x + 40), y: Float(y + 10), r: 1.5))))
      }
    }
    rig.store.append(contentsOf: made, to: rig.first.id)
    return made
  }

  /// A pencil loop round `corners` (page units), `step` samples per side.
  func drawLoop(_ rig: Rig, _ box: CameraBox, around corners: [Vec2], kind: StylusKind = .pencil, at t0: TimeInterval = 10) {
    var points: [Vec2] = []
    for i in 0..<corners.count {
      let a = corners[i], b = corners[(i + 1) % corners.count]
      for k in 0..<12 { points.append(a + (b - a) * (Double(k) / 12)) }
    }
    var time = t0
    rig.tool.stylusBegan(StylusBatch(kind: kind, samples: [sample(rig, box, points[0], t: time)]))
    for p in points.dropFirst() {
      time += 0.01
      rig.tool.stylusMoved(StylusBatch(kind: kind, samples: [sample(rig, box, p, t: time)]))
    }
    rig.tool.stylusEnded(StylusBatch(kind: kind, samples: [sample(rig, box, points[0], t: time + 0.01)]))
  }

  func drag(_ rig: Rig, _ box: CameraBox, from a: Vec2, to b: Vec2, kind: StylusKind = .pencil, steps: Int = 10, t0: TimeInterval = 20, end: Bool = true) {
    rig.tool.stylusBegan(StylusBatch(kind: kind, samples: [sample(rig, box, a, t: t0)]))
    for k in 1...steps {
      rig.tool.stylusMoved(StylusBatch(kind: kind, samples: [sample(rig, box, a + (b - a) * (Double(k) / Double(steps)), t: t0 + Double(k) * 0.01)]))
    }
    if end { rig.tool.stylusEnded(StylusBatch(kind: kind, samples: [sample(rig, box, b, t: t0 + Double(steps + 1) * 0.01)])) }
  }

  func page(_ rig: Rig) -> [Stroke] { rig.store.strokes(on: rig.first.id)?.strokes ?? [] }

  // MARK: Selecting

  func testALoopDrawnWithThePencilSelectsAndTheLoopIsShownWhileItIsDrawn() {
    let (rig, box) = makeRig()
    let made = fill(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(50, 50), t: 1)]))
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(260, 50), t: 1.01)]))
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(260, 160), t: 1.02)]))
    XCTAssertEqual(rig.cursor.loop?.points.count, 3, "the loop is on the page while it is drawn (in notebook units)")
    XCTAssertEqual(simd_distance(rig.cursor.loop?.points[0] ?? .zero, rig.first.rect.origin + Vec2(50, 50)), 0, accuracy: 1e-9, "view to notebook through the camera: equal up to rounding")
    XCTAssertTrue(rig.tool.isBusy)
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(50, 160), t: 1.03)]))
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(50, 50), t: 1.04)]))
    XCTAssertNil(rig.cursor.loop, "closed at lift: the loop gives way to the selection")
    XCTAssertEqual(rig.controller.selection?.strokeSets.first?.strokes.map { $0.id }, [made[0].id, made[1].id])
    XCTAssertEqual(rig.commands.undoCount, 0)
    XCTAssertFalse(rig.tool.isBusy)
  }

  func testATapSelectsAStrokeAndATapOnEmptyPaperClearsAndOffersPasteIfTheClipboardHasInk() {
    let (rig, box) = makeRig()
    let made = fill(rig)
    drag(rig, box, from: Vec2(120, 105), to: Vec2(120, 105), steps: 1)
    XCTAssertEqual(rig.controller.selection?.strokeSets.first?.strokes.map { $0.id }, [made[0].id], "a tap on a stroke selects it")
    // Empty paper, clipboard empty: clear, no offer.
    drag(rig, box, from: Vec2(550, 700), to: Vec2(550, 700), steps: 1, t0: 30)
    XCTAssertNil(rig.controller.selection)
    XCTAssertNil(rig.controller.state.pasteOffer)
    // With ink on the clipboard the tap offers paste where it landed.
    rig.clipboard.write(archive: ClipboardArchive.encode([StrokeClip(strokes: [made[0]])]), image: nil)
    drag(rig, box, from: Vec2(550, 700), to: Vec2(550, 700), steps: 1, t0: 40)
    XCTAssertEqual(rig.controller.state.pasteOffer, rig.first.rect.origin + Vec2(550, 700), accuracy: 0.01)
  }

  // MARK: Grabbing the selection

  func selectFirstRow(_ rig: Rig, _ box: CameraBox) {
    drawLoop(rig, box, around: [Vec2(50, 50), Vec2(460, 50), Vec2(460, 160), Vec2(50, 160)])
    XCTAssertEqual(rig.controller.selection?.count, 4)
  }

  func testATouchOnTheSelectionMovesItWithoutDrawingALoopAndNothingIsCommittedPerFrame() throws {
    let (rig, box) = makeRig()
    let made = fill(rig)
    selectFirstRow(rig, box)
    let before = page(rig)
    let journal = try XCTUnwrap(rig.store.strokes(on: rig.first.id)).journalEnd
    let inside = Vec2(250, 108)
    XCTAssertTrue(rig.tool.claimsTouch(atView: view(rig, box, inside), time: 20), "the arbiter is told this touch is the lasso's")
    XCTAssertFalse(rig.tool.claimsTouch(atView: view(rig, box, Vec2(450, 600)), time: 20))
    // A finger (kind .finger: pencil-only mode lets it through because it was claimed).
    drag(rig, box, from: inside, to: inside + Vec2(60, 200), kind: .finger, steps: 30, end: false)
    XCTAssertTrue(rig.controller.state.isLifted)
    XCTAssertNil(rig.cursor.loop, "no loop is drawn when the touch grabbed the selection")
    XCTAssertEqual(page(rig), before, "30 frames of dragging commit nothing")
    XCTAssertEqual(try XCTUnwrap(rig.store.strokes(on: rig.first.id)).journalEnd, journal)
    XCTAssertEqual(rig.controller.state.transform.tx, 60, accuracy: 1e-6)
    XCTAssertEqual(rig.controller.state.transform.ty, 200, accuracy: 1e-6)
    rig.tool.stylusEnded(StylusBatch(kind: .finger, samples: [sample(rig, box, inside + Vec2(60, 200), t: 21)]))
    XCTAssertEqual(page(rig), before, "still nothing until the scheduled commit")
    rig.queued.run()
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(page(rig).suffix(4).map { $0.id }, made[0..<4].map { $0.id })
    XCTAssertEqual(Double(page(rig).last!.nodes[0].x), 400 + 60, accuracy: 1e-3)
  }

  func testATouchThatMovesLessThanTheSlopLiftsNothing() {
    let (rig, box) = makeRig()
    fill(rig)
    selectFirstRow(rig, box)
    let before = page(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250, 108), t: 20)]))
    rig.tool.stylusMoved(StylusBatch(kind: .finger, samples: [ViewSample(position: view(rig, box, Vec2(250, 108)) + Vec2(1.5, 0), time: 20.01)]))
    XCTAssertFalse(rig.controller.state.isLifted, "1.5 points of travel: not yet a drag")
    rig.tool.stylusCancelled(.secondFinger)   // the first finger of a pinch
    XCTAssertFalse(rig.controller.state.isLifted)
    XCTAssertEqual(page(rig), before)
    XCTAssertEqual(rig.commands.undoCount, 0)
    XCTAssertNotNil(rig.controller.selection, "and the selection is still there")
    XCTAssertFalse(rig.tool.isBusy)
  }

  func testASecondFingerAfterTheSlopLeavesTheSelectionWhereItWasDragged() {
    let (rig, box) = makeRig()
    fill(rig)
    selectFirstRow(rig, box)
    drag(rig, box, from: Vec2(250, 108), to: Vec2(250, 208), kind: .finger, end: false)
    XCTAssertTrue(rig.controller.state.isLifted)
    rig.tool.stylusCancelled(.secondFinger)
    rig.queued.run()
    XCTAssertEqual(rig.commands.undoCount, 1, "what it moved is kept")
    XCTAssertFalse(rig.controller.state.isLifted)
  }

  func testACornerResizesUniformlyAboutTheOppositeCornerAndTheTopHandleRotates() throws {
    let (rig, box) = makeRig()
    let made = fill(rig)
    selectFirstRow(rig, box)
    let selection = try XCTUnwrap(rig.controller.selection)
    let b = selection.bounds
    // Drag the bottom-right corner out to 1.5 times the diagonal.
    let corner = Vec2(b.maxX, b.maxY)
    let target = Vec2(b.minX, b.minY) + (corner - Vec2(b.minX, b.minY)) * 1.5
    drag(rig, box, from: corner, to: target, steps: 12)
    rig.queued.run()
    XCTAssertEqual(rig.commands.nextUndoName, "resize")
    let moved = page(rig).suffix(4)
    for (m, o) in zip(moved, made[0..<4]) {
      XCTAssertEqual(m.nodes[0].r, o.nodes[0].r * 1.5, accuracy: 1e-4, "widths scale with the ink")
      XCTAssertEqual(Double(m.nodes[0].x), b.minX + (Double(o.nodes[0].x) - b.minX) * 1.5, accuracy: 1e-2, "about the opposite corner")
    }
    // The rotate handle is above the top edge; turn the new box a quarter turn.
    let nb = try XCTUnwrap(rig.controller.selection).bounds
    let geometry = SelectionGeometry(base: nb, pageOrigin: rig.first.rect.origin)
    let handleView = geometry.rotateHandle(box.camera)
    let centre = view(rig, box, nb.mid)
    let radius = simd_length(handleView - centre)
    let quarter = centre + Vec2(radius, 0)   // the handle was straight above the middle; a quarter turn clockwise is to the right
    let before = page(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [ViewSample(position: handleView, time: 40)]))
    for k in 1...10 {
      let a = -Double.pi / 2 + Double.pi / 2 * Double(k) / 10
      rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [ViewSample(position: centre + Vec2(cos(a), sin(a)) * radius, time: 40 + Double(k) * 0.01)]))
    }
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [ViewSample(position: quarter, time: 41)]))
    rig.queued.run()
    XCTAssertEqual(rig.commands.nextUndoName, "rotate")
    XCTAssertEqual(rig.commands.undoCount, 2)
    let turned = page(rig).suffix(4)
    for (m, o) in zip(turned, before.suffix(4)) {
      XCTAssertEqual(m.nodes[0].r, o.nodes[0].r, accuracy: 1e-4, "a rotation keeps the widths")
    }
    XCTAssertEqual(try XCTUnwrap(rig.controller.selection).count, 4)
  }

  // MARK: Tool switching, claiming

  func testSwitchingToolDropsTheSelectionAndCommitsADragInProgress() {
    let (rig, box) = makeRig()
    fill(rig)
    selectFirstRow(rig, box)
    XCTAssertNotNil(rig.controller.selection)
    rig.tools.select(.pen)
    XCTAssertNil(rig.controller.selection, "tapping another tool drops the selection")

    selectLassoAgain(rig, box)
    drag(rig, box, from: Vec2(250, 108), to: Vec2(250, 158), kind: .pencil, end: false)
    rig.tools.select(.eraser)
    XCTAssertEqual(rig.commands.undoCount, 1, "a drag in progress is kept")
    XCTAssertNil(rig.controller.selection)
    XCTAssertNil(rig.controller.state.selection)
    XCTAssertFalse(rig.controller.state.isLifted)
  }

  func selectLassoAgain(_ rig: Rig, _ box: CameraBox) {
    rig.tools.select(.lasso)
    selectFirstRow(rig, box)
  }

  func testTheArbiterGivesALoneFingerOnTheSelectionToTheLassoEvenInPencilOnlyMode() {
    let arbiter = TouchArbiter(pencilOnly: true)
    var claimed = Set<Int>()
    arbiter.stylusClaim = { p, _ in p.x < 100 }
    XCTAssertEqual(arbiter.fingerBegan(1, majorRadius: 10, at: 1, position: Vec2(500, 500)), .movement, "outside the selection a finger moves the page")
    arbiter.fingerEnded(1)
    XCTAssertEqual(arbiter.fingerBegan(2, majorRadius: 10, at: 2, position: Vec2(50, 50)), .stylus, "on the selection it is the lasso's")
    claimed.insert(2)
    final class Spy: TouchArbiterObserver { var changes = 0; func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter) { changes += 1 } }
    let spy = Spy()
    arbiter.observers.add(spy)
    XCTAssertEqual(arbiter.fingerBegan(3, majorRadius: 10, at: 2.1, position: Vec2(400, 400)), .movement, "a second finger moves the page")
    XCTAssertEqual(arbiter.role(of: 2), .movement, "and takes the first one with it: two fingers pan and zoom with a selection up")
    XCTAssertEqual(spy.changes, 1)
    XCTAssertEqual(claimed.count, 1)
    // A palm is never claimed: beside fingers moving the page the bar is the pinch's 70, alone it is 40.
    XCTAssertEqual(arbiter.fingerBegan(4, majorRadius: 75, at: 3, position: Vec2(50, 50)), .ignored)
    arbiter.fingerEnded(2); arbiter.fingerEnded(3); arbiter.fingerEnded(4)
    XCTAssertEqual(arbiter.fingerBegan(5, majorRadius: 45, at: 4, position: Vec2(50, 50)), .ignored, "a lone 45 on the selection is a palm, not the lasso's")
    // With no claim set (any other tool), pencil-only keeps its old rule.
    let plain = TouchArbiter(pencilOnly: true)
    XCTAssertEqual(plain.fingerBegan(1, majorRadius: 10, at: 1, position: Vec2(50, 50)), .movement)
  }

  func testTheLoopOnTheCursorIsAnObservableValue() {
    final class Spy: ToolCursorObserver { var n = 0; func toolCursorDidChange(_ cursor: ToolCursor) { n += 1 } }
    let cursor = ToolCursor()
    let spy = Spy()
    cursor.observers.add(spy)
    cursor.showLoop([Vec2(1, 1), Vec2(2, 2)])
    cursor.hideLoop()
    cursor.hideLoop()
    XCTAssertEqual(spy.n, 2, "a change is announced; hiding what is not there is not")
    XCTAssertNil(cursor.loop)
  }
}

private func XCTAssertEqual(_ a: Vec2?, _ b: Vec2, accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
  guard let a else { return XCTFail("nil", file: file, line: line) }
  XCTAssertEqual(a.x, b.x, accuracy: accuracy, file: file, line: line)
  XCTAssertEqual(a.y, b.y, accuracy: accuracy, file: file, line: line)
}
