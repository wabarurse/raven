import XCTest
import simd
@testable import InkCore

/// The lasso tool over a scripted camera and the real controller: loops (closed by a straight line when open), taps (inside the area: the
/// menu; outside: clear), grabbing a selection with the Pencil or a finger, the slop, resize by the corner handles, a second finger,
/// switching tools, the arbiter's claim.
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

  func testAnOpenLoopIsClosedByAStraightLineFromItsLastPointToItsFirstAndThatShapeSelects() throws {
    let (rig, box) = makeRig()
    let made = fill(rig)
    // (50,50) > (460,50) > (460,250) > (250,250), lifted there: the closing line runs back diagonally to (50,50).
    let points = [Vec2(50, 50), Vec2(460, 50), Vec2(460, 250), Vec2(250, 250)]
    var path: [Vec2] = []
    for i in 0..<(points.count - 1) { for k in 0..<12 { path.append(points[i] + (points[i + 1] - points[i]) * (Double(k) / 12)) } }
    path.append(points[3])
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, path[0], t: 10)]))
    for (n, p) in path.dropFirst().enumerated() { rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, p, t: 10 + Double(n + 1) * 0.01)])) }
    XCTAssertEqual(rig.cursor.loop?.points.first.map { $0 - rig.first.rect.origin }, Vec2(50, 50), "the loop shown live starts at the first point; the renderer joins its end back to it")
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, path.last!, t: 11)]))
    let selection = try XCTUnwrap(rig.controller.selection)
    let ids = Set(selection.strokeSets.flatMap { $0.strokes.map { $0.id } })
    // Row 1 is inside; of row 2 the strokes right of the diagonal are in and the one left of it (x 100) is out; row 3 is below.
    XCTAssertEqual(ids, Set([0, 1, 2, 3, 5, 6, 7].map { made[$0].id }))
    // The outline is that closed polygon: the diagonal closing line is part of its edge, so a point just left of it is outside.
    XCTAssertTrue(LassoOutline.contains(Vec2(300, 200), in: selection.outline))
    XCTAssertFalse(LassoOutline.contains(Vec2(120, 200), in: selection.outline))
    XCTAssertEqual(selection.area.minX, 50, accuracy: 1)
    XCTAssertEqual(selection.area.maxY, 250, accuracy: 1)
  }

  func testATapPicksNoStrokeAndOffersNoPasteEvenWithInkOnTheClipboardOnlyAHoldDoes() {
    let (rig, box) = makeRig()
    let made = fill(rig)
    rig.clipboard.write(archive: ClipboardArchive.encode([StrokeClip(strokes: [made[0]])]), image: nil)
    drag(rig, box, from: Vec2(120, 105), to: Vec2(120, 105), steps: 1)
    XCTAssertNil(rig.controller.selection, "a tap on a stroke selects nothing: the lasso selects areas")
    drag(rig, box, from: Vec2(550, 700), to: Vec2(550, 700), steps: 1, t0: 30)
    XCTAssertNil(rig.controller.state.pasteOffer, "a tap on empty paper no longer offers paste, though the clipboard has ink")
  }

  func testAHoldThatOfferedPasteIsNotClearedByItsOwnLiftAndTheNextTapClearsTheOffer() {
    let (rig, box) = makeRig()
    let made = fill(rig)
    rig.clipboard.write(archive: ClipboardArchive.encode([StrokeClip(strokes: [made[0]])]), image: nil)
    let at = Vec2(550, 700)
    // A finger rests on empty paper (the lasso's loop session); half a second in, the view controller's recognizer offers paste.
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, at, t: 50)]))
    rig.tool.stylusMoved(StylusBatch(kind: .finger, samples: [sample(rig, box, at + Vec2(1, 1), t: 50.3)]))
    XCTAssertTrue(rig.controller.offerPasteHeld(at: rig.first.rect.origin + at))
    rig.tool.stylusEnded(StylusBatch(kind: .finger, samples: [sample(rig, box, at + Vec2(1, 1), t: 51)]))
    XCTAssertEqual(rig.controller.state.pasteOffer, rig.first.rect.origin + at, accuracy: 0.01)   // the lift of the holding finger leaves the offer
    XCTAssertNil(rig.controller.selection, "and selects nothing")
    // The next touch on the page is the user's next intent: a tap clears the offer.
    drag(rig, box, from: Vec2(300, 500), to: Vec2(300, 500), steps: 1, t0: 60)
    XCTAssertNil(rig.controller.state.pasteOffer)
  }

  func testALoopThatPausedLongEnoughToOfferPasteAndThenWentOnStillSelects() {
    let (rig, box) = makeRig()
    let made = fill(rig)
    rig.clipboard.write(archive: ClipboardArchive.encode([StrokeClip(strokes: [made[0]])]), image: nil)
    let corners = [Vec2(50, 50), Vec2(460, 50), Vec2(460, 160), Vec2(50, 160)]
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, corners[0], t: 50)]))
    XCTAssertTrue(rig.controller.offerPasteHeld(at: rig.first.rect.origin + corners[0]))   // the finger rested half a second
    rig.controller.endHeldOffer()   // then travelled past 10 points: the view controller's hold is over (`pasteHoldChanged`)
    var t = 50.6
    for i in 0..<4 {
      let a = corners[i], b = corners[(i + 1) % 4]
      for k in 1...12 { t += 0.01; rig.tool.stylusMoved(StylusBatch(kind: .finger, samples: [sample(rig, box, a + (b - a) * (Double(k) / 12), t: t)])) }
    }
    rig.tool.stylusEnded(StylusBatch(kind: .finger, samples: [sample(rig, box, corners[0], t: t + 0.01)]))
    XCTAssertEqual(rig.controller.selection?.count, 4, "the loop selected the first row")
  }

  func testAHoldOnEmptyPaperTakesTheSelectionDownAndOffersNothingWithoutInk() {
    let (rig, box) = makeRig()
    fill(rig)
    selectFirstRow(rig, box)
    XCTAssertFalse(rig.controller.offerPasteHeld(at: Vec2(500, 700)), "no ink on the clipboard: nothing offered")
    XCTAssertNotNil(rig.controller.selection, "and the selection stays")
    rig.clipboard.write(archive: ClipboardArchive.encode([StrokeClip(strokes: page(rig))]), image: nil)
    XCTAssertTrue(rig.controller.offerPasteHeld(at: Vec2(500, 700)))
    XCTAssertNil(rig.controller.selection, "the paste will make its own selection")
    XCTAssertEqual(rig.controller.state.pasteOffer, Vec2(500, 700), accuracy: 1e-9)
  }

  func testATapInsideTheAreaShowsTheMenuAgainHidesItAndATapOutsideClearsTheSelection() {
    let (rig, box) = makeRig()
    fill(rig)
    selectFirstRow(rig, box)
    XCTAssertFalse(rig.controller.state.menuVisible, "no automatic menu after the lift")
    // Inside the area, on paper with no ink under the finger (the area is what counts, not the strokes).
    drag(rig, box, from: Vec2(250, 150), to: Vec2(250, 150), kind: .finger, steps: 1, t0: 30)
    XCTAssertTrue(rig.controller.state.menuVisible)
    XCTAssertNotNil(rig.controller.selection)
    XCTAssertFalse(rig.controller.state.isLifted)
    XCTAssertEqual(rig.commands.undoCount, 0, "a tap moves nothing")
    drag(rig, box, from: Vec2(250, 150), to: Vec2(250, 150), steps: 1, t0: 40)
    XCTAssertFalse(rig.controller.state.menuVisible, "tap again: hidden")
    XCTAssertNotNil(rig.controller.selection)
    drag(rig, box, from: Vec2(250, 150), to: Vec2(250, 150), steps: 1, t0: 50)
    XCTAssertTrue(rig.controller.state.menuVisible)
    drag(rig, box, from: Vec2(550, 700), to: Vec2(550, 700), steps: 1, t0: 60)
    XCTAssertNil(rig.controller.selection, "tap outside the area: cleared")
    XCTAssertFalse(rig.controller.state.menuVisible)
  }

  func testAFingersTapThatJittersPastTheSlopStillOnlyTogglesTheMenuAndMovesNothing() {
    let (rig, box) = makeRig()
    fill(rig)
    selectFirstRow(rig, box)
    let at = Vec2(250, 150)
    for (n, t0) in [(0, 30.0), (1, 40.0)] {
      rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, at, t: t0)]))
      rig.tool.stylusMoved(StylusBatch(kind: .finger, samples: [ViewSample(position: view(rig, box, at) + Vec2(4.5, 0), time: t0 + 0.03)]))
      XCTAssertTrue(rig.controller.state.isLifted, "4.5 points of jitter is past the 3-point slop: lifted while the finger is down")
      rig.tool.stylusEnded(StylusBatch(kind: .finger, samples: [ViewSample(position: view(rig, box, at) + Vec2(4.5, 0), time: t0 + 0.08)]))
      rig.queued.run()
      XCTAssertFalse(rig.controller.state.isLifted)
      XCTAssertEqual(rig.controller.state.menuVisible, n == 0, "tap \(n + 1)")
      XCTAssertEqual(rig.commands.undoCount, 0, "nothing was moved")
      XCTAssertEqual(rig.controller.selection?.area.minX ?? 0, 50, accuracy: 1)
    }
  }

  func testADragMovesTheAreaWithTheSelectionAndHidesTheMenu() throws {
    let (rig, box) = makeRig()
    fill(rig)
    selectFirstRow(rig, box)
    drag(rig, box, from: Vec2(250, 150), to: Vec2(250, 150), steps: 1, t0: 30)
    XCTAssertTrue(rig.controller.state.menuVisible)
    let before = try XCTUnwrap(rig.controller.selection)
    drag(rig, box, from: Vec2(250, 150), to: Vec2(310, 350), steps: 12, t0: 40)
    rig.queued.run()
    let after = try XCTUnwrap(rig.controller.selection)
    XCTAssertFalse(rig.controller.state.menuVisible, "moving the selection hides its menu")
    XCTAssertEqual(after.area.minX, before.area.minX + 60, accuracy: 1e-6)
    XCTAssertEqual(after.area.minY, before.area.minY + 200, accuracy: 1e-6)
    XCTAssertEqual(after.outline.count, before.outline.count, "the outline went with the strokes")
    for (a, b) in zip(after.outline, before.outline) { XCTAssertEqual(simd_distance(a, b + Vec2(60, 200)), 0, accuracy: 1e-6) }
  }

  func testAPointInTheAreaBesideTheInkGrabsAndOneOutsideTheOutlineDoesNot() {
    let (rig, box) = makeRig()
    fill(rig)
    drawLoop(rig, box, around: [Vec2(50, 50), Vec2(460, 50), Vec2(460, 160), Vec2(50, 160)])
    XCTAssertTrue(rig.tool.claimsTouch(atView: view(rig, box, Vec2(250, 150)), time: 20), "inside the area, away from every stroke")
    XCTAssertFalse(rig.tool.claimsTouch(atView: view(rig, box, Vec2(250, 190)), time: 20), "below the outline: not the selection's")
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

  // MARK: A pasted selection drags like a lassoed one

  /// Selects the first row, copies it, clears, and pastes it at `at` of the first page (the menu's route: `paste(at:)`).
  func copyAndPasteFirstRow(_ rig: Rig, _ box: CameraBox, at: Vec2) {
    selectFirstRow(rig, box)
    XCTAssertTrue(rig.controller.copy())
    rig.controller.clear()
    XCTAssertTrue(rig.controller.paste(at: rig.first.rect.origin + at))
    XCTAssertEqual(rig.controller.selection?.count, 4)
  }

  func testAPastedCopyIsGrabbedAndDraggedWithAFingerAndThePencilAndTheOriginalStays() throws {
    for kind in [StylusKind.finger, .pencil] {
      let (rig, box) = makeRig()
      let made = fill(rig)
      copyAndPasteFirstRow(rig, box, at: Vec2(300, 600))
      let pasted = try XCTUnwrap(rig.controller.selection)
      let pastedIDs = Set(pasted.strokeSets.flatMap { $0.strokes.map { $0.id } })
      let start = view(rig, box, pasted.area.mid)
      XCTAssertTrue(rig.tool.claimsTouch(atView: start, time: 20), "the arbiter hands the touch on the pasted copy to the lasso (\(kind))")
      let undoBefore = rig.commands.undoCount
      drag(rig, box, from: pasted.area.mid, to: pasted.area.mid + Vec2(-50, -300), kind: kind, steps: 20)
      XCTAssertNil(rig.cursor.loop, "no loop is drawn: the touch grabbed the copy (\(kind))")
      rig.queued.run()
      XCTAssertEqual(rig.commands.undoCount, undoBefore + 1, "one undo step for the move (\(kind))")
      let all = page(rig)
      for original in made { XCTAssertEqual(all.first { $0.id == original.id }?.nodes, original.nodes, "the original did not move (\(kind))") }
      let moved = all.filter { pastedIDs.contains($0.id) }
      XCTAssertEqual(moved.count, 4)
      XCTAssertEqual(rig.controller.selection?.area.mid.y ?? 0, pasted.area.mid.y - 300, accuracy: 1e-3, "the selection followed (\(kind))")
    }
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

  func testACornerOfTheAreasBoundsResizesUniformlyAboutTheOppositeCornerAndThereIsNoRotateHandle() throws {
    let (rig, box) = makeRig()
    let made = fill(rig)
    selectFirstRow(rig, box)
    let selection = try XCTUnwrap(rig.controller.selection)
    let b = selection.area
    // Drag the bottom-right corner of the area's bounds out to 1.5 times the diagonal.
    let corner = Vec2(b.maxX, b.maxY)
    let target = Vec2(b.minX, b.minY) + (corner - Vec2(b.minX, b.minY)) * 1.5
    drag(rig, box, from: corner, to: target, steps: 12)
    rig.queued.run()
    XCTAssertEqual(rig.commands.nextUndoName, "resize")
    XCTAssertEqual(rig.commands.undoCount, 1)
    let moved = page(rig).suffix(4)
    for (m, o) in zip(moved, made[0..<4]) {
      XCTAssertEqual(m.nodes[0].r, o.nodes[0].r * 1.5, accuracy: 1e-4, "widths scale with the ink")
      XCTAssertEqual(Double(m.nodes[0].x), b.minX + (Double(o.nodes[0].x) - b.minX) * 1.5, accuracy: 1e-2, "about the opposite corner")
    }
    let resized = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(resized.area.width, b.width * 1.5, accuracy: 1e-3, "the outline scaled with the ink")
    XCTAssertEqual(resized.area.height, b.height * 1.5, accuracy: 1e-3)
    // Where the rotate handle used to be (above the middle of the top edge) a touch is no longer the selection's.
    let above = Vec2(resized.area.mid.x, resized.area.minY - 36 / box.camera.zoom)
    XCTAssertFalse(rig.tool.claimsTouch(atView: view(rig, box, above), time: 60), "no rotate handle: this starts a new loop")
  }

  func testAPencilLoopStartedBesideACornerHandleDrawsALoopWhileAFingerThereStillGrabsTheHandle() throws {
    let (rig, box) = makeRig()
    let made = fill(rig)
    selectFirstRow(rig, box)
    let b = try XCTUnwrap(rig.controller.selection).area
    // 13 units (18 view points at 1.4) under the bottom-left corner: past the Pencil's reach, inside the finger's.
    let beside = Vec2(b.minX, b.maxY + 13)
    XCTAssertTrue(rig.tool.claimsTouch(atView: view(rig, box, beside), time: 30), "a finger there grabs the corner")
    drawLoop(rig, box, around: [beside, Vec2(460, beside.y), Vec2(460, 260), Vec2(b.minX, 260)], at: 40)
    let selection = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(selection.count, 4, "the Pencil drew a new loop: the second row")
    XCTAssertGreaterThan(selection.bounds.minY, Double(made[0].nodes[0].y) + 50)
    XCTAssertEqual(page(rig).map { $0.id }, made.map { $0.id }, "nothing moved")
    XCTAssertEqual(rig.commands.undoCount, 0, "nothing was resized")
    // The Pencil right on the 4-point disc still resizes.
    let nb = selection.area
    drag(rig, box, from: Vec2(nb.maxX, nb.maxY) + Vec2(4, 4) / box.camera.zoom, to: Vec2(nb.maxX + 60, nb.maxY + 30), t0: 50)
    rig.queued.run()
    XCTAssertEqual(rig.commands.nextUndoName, "resize")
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
