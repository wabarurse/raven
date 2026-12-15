import XCTest
import simd
@testable import InkCore

/// The selection controller over a real store and undo stack: select, drag (nothing committed until the drop, then ONE command),
/// z-order, a move onto another page, copy, cut, paste, duplicate and delete, each one undo step that restores ids and order exactly.
final class SelectionTests: XCTestCase {
  struct Rig {
    let document: Document
    let layout: NotebookLayout
    let store: StrokeStore
    let commands: CommandStack
    let controller: SelectionController
    let clipboard: MemoryClipboard
    var first: PageFrame { layout.frames[0] }
    var second: PageFrame { layout.frames[1] }
  }

  func makeRig(pages: Int = 2) -> Rig {
    let document = Document(pageCount: pages)
    let layout = NotebookLayout(document: document)
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let clipboard = MemoryClipboard()
    let controller = SelectionController(store: store, commands: commands, layout: { layout }, clipboard: clipboard)
    return Rig(document: document, layout: layout, store: store, commands: commands, controller: controller, clipboard: clipboard)
  }

  func node(_ x: Double, _ y: Double, _ r: Double = 1.5) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  /// A row of short strokes along y: strokes `from` ..< `to` of a numbering, each 30 wide, 40 apart, in colours that differ.
  @discardableResult
  func fill(_ rig: Rig, count: Int, y: Double = 100, on page: PageFrame? = nil) -> [Stroke] {
    let frame = page ?? rig.first
    var made: [Stroke] = []
    for k in 0..<count {
      let x = 30 + Double(k % 12) * 40, row = Double(k / 12) * 30
      made.append(Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: UInt32(0x202020 + k * 0x010203)), nodes: StrokeChain.line(from: node(x, y + row), to: node(x + 30, y + row + 5))))
    }
    rig.store.append(contentsOf: made, to: frame.id)
    return made
  }

  func strokes(_ rig: Rig, _ frame: PageFrame? = nil) -> [Stroke] { rig.store.strokes(on: (frame ?? rig.first).id)?.strokes ?? [] }

  func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [Vec2] { [Vec2(x0, y0), Vec2(x1, y0), Vec2(x1, y1), Vec2(x0, y1)] }

  // MARK: Selecting

  func testALoopSelectsTheStrokesInsideInZOrderAndAnEmptyLoopClears() {
    let rig = makeRig()
    let made = fill(rig, count: 24)
    XCTAssertTrue(rig.controller.select(loop: square(0, 80, 250, 125), on: rig.first))   // the first row's first six strokes
    let selection = try? XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(selection?.count, 6)
    XCTAssertEqual(selection?.strokeSets.first?.strokes.map { $0.id }, made[0..<6].map { $0.id }, "bottom first, as on the page")
    XCTAssertEqual(selection?.page, rig.first.id)
    XCTAssertEqual(selection?.bounds.minX ?? 0, 30 - 1.5, accuracy: 0.1)
    XCTAssertFalse(rig.controller.select(loop: square(500, 600, 560, 700), on: rig.first), "nothing inside")
    XCTAssertNil(rig.controller.selection)
    XCTAssertEqual(rig.commands.undoCount, 0, "selecting is no undo step")
  }

  func testALoopSelectionKeepsTheClosedLoopAsItsAreaAndAPastedOneHasItsItemsBoundsAsAnArea() throws {
    let rig = makeRig()
    fill(rig, count: 6)
    // Three corners of a rectangle, lifted at the third: the closing line is the fourth side.
    rig.controller.select(loop: [Vec2(0, 80), Vec2(250, 80), Vec2(250, 125)], on: rig.first)
    let selection = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(selection.outline.count, 3)
    XCTAssertEqual(selection.area, Rect(x: 0, y: 80, width: 250, height: 45))
    XCTAssertTrue(LassoOutline.contains(Vec2(200, 100), in: selection.outline), "inside the triangle the closing line makes")
    XCTAssertFalse(LassoOutline.contains(Vec2(20, 120), in: selection.outline), "beyond the closing line")
    rig.controller.copy()
    XCTAssertTrue(rig.controller.paste(at: rig.first.rect.origin + Vec2(300, 400)))
    let pasted = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(pasted.outline.count, 4)
    XCTAssertEqual(pasted.area, pasted.bounds)
  }

  func testTheMenuBelongsToTheSelectionAndAnyNewSelectionHidesIt() {
    let rig = makeRig()
    fill(rig, count: 6)
    rig.controller.toggleMenu()
    XCTAssertFalse(rig.controller.state.menuVisible, "nothing selected: no menu")
    rig.controller.select(loop: square(0, 80, 250, 125), on: rig.first)
    XCTAssertFalse(rig.controller.state.menuVisible)
    rig.controller.toggleMenu()
    XCTAssertTrue(rig.controller.state.menuVisible)
    rig.controller.toggleMenu()
    XCTAssertFalse(rig.controller.state.menuVisible)
    rig.controller.toggleMenu()
    rig.controller.hideMenu()
    XCTAssertFalse(rig.controller.state.menuVisible)
    rig.controller.toggleMenu()
    rig.controller.select(loop: square(0, 80, 250, 125), on: rig.first)
    XCTAssertFalse(rig.controller.state.menuVisible, "a new selection starts without it")
    rig.controller.toggleMenu()
    rig.controller.clear()
    XCTAssertFalse(rig.controller.state.menuVisible)
  }

  // MARK: Dragging: nothing committed, then one command

  func testADragCommitsNothingUntilTheDropAndTheDropIsOneCommandThatPutsTheStrokesOnTop() throws {
    let rig = makeRig()
    let made = fill(rig, count: 24)
    let before = strokes(rig)
    rig.controller.select(loop: square(0, 80, 250, 125), on: rig.first)
    let page = try XCTUnwrap(rig.store.strokes(on: rig.first.id))
    let journal = page.journalEnd
    var queued: [() -> Void] = []
    rig.controller.schedule = { queued.append($0) }

    rig.controller.beginDrag()
    XCTAssertTrue(rig.controller.state.isLifted)
    XCTAssertEqual(rig.controller.state.hidden(on: rig.first.id), Set(made[0..<6].map { $0.id }))
    XCTAssertTrue(rig.controller.state.hidden(on: rig.second.id).isEmpty)
    for step in 1...200 { rig.controller.updateDrag(.translation(Vec2(Double(step) * 0.5, Double(step) * 0.25))) }
    XCTAssertEqual(page.journalEnd, journal, "200 frames of dragging: the store was not touched")
    XCTAssertEqual(strokes(rig), before)
    XCTAssertEqual(rig.commands.undoCount, 0)

    let t = Similarity2D.translation(Vec2(100, 50))
    rig.controller.updateDrag(t)
    rig.controller.endDrag(name: "move")
    XCTAssertEqual(queued.count, 1, "the commit is scheduled for after the frame")
    XCTAssertEqual(strokes(rig), before, "until it runs the model is as it was and the layer keeps drawing")
    XCTAssertTrue(rig.controller.state.isLifted)
    queued.removeFirst()()

    XCTAssertEqual(rig.commands.undoCount, 1, "ONE undo step for the whole drag")
    XCTAssertEqual(rig.commands.nextUndoName, "move")
    XCTAssertEqual(page.journalEnd, journal + 1, "ONE edit through the store")
    let after = strokes(rig)
    XCTAssertEqual(after.map { $0.id }, made[6...].map { $0.id } + made[0..<6].map { $0.id }, "the moved strokes are on top, in their own order")
    for (moved, original) in zip(after.suffix(6), made[0..<6]) {
      XCTAssertEqual(moved, original.transformed(by: t), "the stroke is its original moved by exactly the transform")
    }
    XCTAssertFalse(rig.controller.state.isLifted)
    XCTAssertTrue(rig.controller.state.hidden(on: rig.first.id).isEmpty)
    XCTAssertEqual(rig.controller.selection?.count, 6, "the moved strokes are what is selected now")
    XCTAssertEqual(rig.controller.selection?.bounds.minX ?? 0, 30 - 1.5 + 100, accuracy: 0.1)

    XCTAssertTrue(rig.commands.undo())
    XCTAssertEqual(strokes(rig), before, "undo: the exact strokes, ids and order")
    XCTAssertNil(rig.controller.selection, "undo ends the selection")
    XCTAssertTrue(rig.commands.redo())
    XCTAssertEqual(strokes(rig), after)
    XCTAssertEqual(page.journalEnd, journal + 3)
  }

  func testResizeAndRotateScaleTheRadiiAndComposeAsOneStep() throws {
    let rig = makeRig()
    let made = fill(rig, count: 4)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    var queued: [() -> Void] = []
    rig.controller.schedule = { queued.append($0) }
    let box = try XCTUnwrap(rig.controller.selection).bounds
    let gesture = SelectionGesture(kind: .resize(corner: 2), base: box, start: Vec2(box.maxX, box.maxY))
    rig.controller.beginDrag()
    let t = gesture.transform(at: Vec2(box.minX + (box.maxX - box.minX) * 2, box.minY + (box.maxY - box.minY) * 2))
    XCTAssertEqual(t.scale, 2, accuracy: 1e-9, "dragging the corner to twice the diagonal doubles the size")
    XCTAssertEqual(t.apply(Vec2(box.minX, box.minY)).x, box.minX, accuracy: 1e-9, "the opposite corner stays")
    rig.controller.updateDrag(t)
    rig.controller.endDrag(name: gesture.commandName)
    queued.removeFirst()()
    XCTAssertEqual(rig.commands.nextUndoName, "resize")
    let moved = strokes(rig).suffix(4)
    for (m, o) in zip(moved, made) {
      XCTAssertEqual(m.nodes[0].r, o.nodes[0].r * 2, accuracy: 1e-5, "stroke widths scale with it")
      XCTAssertEqual(Double(m.nodes[0].x), t.apply(o.nodes[0].point).x, accuracy: 1e-3)
    }
    rig.commands.undo()
    XCTAssertEqual(strokes(rig).map { $0.id }, made.map { $0.id })
  }

  func testADropOnAnotherPageMovesTheStrokesThereAndUndoRestoresBothPages() throws {
    let rig = makeRig()
    let made = fill(rig, count: 6)
    fill(rig, count: 3, y: 400, on: rig.second)
    let page2Before = strokes(rig, rig.second)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    var queued: [() -> Void] = []
    rig.controller.schedule = { queued.append($0) }
    // Drag by one page height plus the gap and a bit sideways: the selection's middle ends up on the second page.
    let down = rig.second.rect.minY - rig.first.rect.minY
    rig.controller.beginDrag()
    rig.controller.updateDrag(.translation(Vec2(20, down)))
    XCTAssertEqual(rig.controller.state.targetPage, rig.second.id, "the page under the selection's middle")
    XCTAssertEqual(rig.controller.state.targetOffset.y, rig.first.rect.minY - rig.second.rect.minY, accuracy: 1e-9)
    rig.controller.endDrag(name: "move")
    queued.removeFirst()()

    XCTAssertEqual(strokes(rig).count, 0, "page 1 had only those six")
    let landed = strokes(rig, rig.second)
    XCTAssertEqual(landed.count, 9)
    XCTAssertEqual(Array(landed.suffix(6)).map { $0.id }, made.map { $0.id }, "same ids, on top of page 2's own")
    for (m, o) in zip(landed.suffix(6), made) {
      XCTAssertEqual(Double(m.nodes[0].x), o.nodes[0].point.x + 20, accuracy: 1e-3)
      XCTAssertEqual(Double(m.nodes[0].y), o.nodes[0].point.y + down + (rig.first.rect.minY - rig.second.rect.minY), accuracy: 1e-3, "in page 2's own units")
    }
    XCTAssertEqual(rig.controller.selection?.page, rig.second.id)
    XCTAssertEqual(rig.commands.undoCount, 1)
    rig.commands.undo()
    XCTAssertEqual(strokes(rig).map { $0.id }, made.map { $0.id })
    XCTAssertEqual(strokes(rig, rig.second), page2Before)
    rig.commands.redo()
    XCTAssertEqual(strokes(rig, rig.second).count, 9)
  }

  /// A resize or a turn never changes the page: a selection near the bottom of page 1 grown about its top corner until its middle is
  /// below the page stays on page 1 (clipped by its edge), where it jumped to page 2 before.
  func testAResizeOrATurnStaysOnTheSelectionsPage() throws {
    let rig = makeRig()
    _ = fill(rig, count: 24, y: 690)
    rig.controller.select(loop: square(0, 670, 540, 745), on: rig.first)
    let box = try XCTUnwrap(rig.controller.selection).bounds
    rig.controller.beginDrag()
    rig.controller.updateDrag(.scale(30, about: Vec2(box.minX, box.minY)))
    XCTAssertGreaterThan(rig.first.rect.minY + box.minY + 30 * (box.mid.y - box.minY), rig.first.rect.maxY, "the middle is below page 1")
    XCTAssertEqual(rig.controller.state.targetPage, rig.first.id)
    rig.controller.updateDrag(.rotation(2, about: Vec2(box.mid.x, box.maxY + 200)))
    XCTAssertEqual(rig.controller.state.targetPage, rig.first.id)
    rig.controller.updateDrag(.translation(Vec2(0, rig.second.rect.minY - rig.first.rect.minY)))
    XCTAssertEqual(rig.controller.state.targetPage, rig.second.id, "a move still goes to the page under the middle")
    rig.controller.cancelDrag()
  }

  func testARotatedAndResizedSelectionCarriesItsOutlineAndKeepsTheStrokesInsideIt() throws {
    let rig = makeRig()
    fill(rig, count: 6)
    rig.controller.select(loop: square(0, 80, 250, 125), on: rig.first)
    let before = try XCTUnwrap(rig.controller.selection)
    let turn = Similarity2D.rotation(Double.pi / 2, about: before.area.mid).then(.scale(2, about: before.area.mid))
    rig.controller.beginDrag()
    rig.controller.updateDrag(turn)
    rig.controller.endDrag(name: "rotate")
    rig.controller.flush()
    let after = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(rig.commands.nextUndoName, "rotate")
    XCTAssertEqual(after.outline.count, before.outline.count)
    for (a, b) in zip(after.outline, before.outline) { XCTAssertEqual(simd_distance(a, turn.apply(b)), 0, accuracy: 1e-6) }
    XCTAssertEqual(after.area.width, before.area.height * 2, accuracy: 1e-6, "a quarter turn swaps the sides, and the scale doubles them")
    let mask = LassoMask(loop: after.outline)
    for stroke in after.strokeSets.flatMap({ $0.strokes }) {
      XCTAssertGreaterThanOrEqual(StrokeSelector.insideShare(of: stroke, in: mask), StrokeSelector.selectedShare, "what was inside the area still is")
    }
  }

  func testOverAGapTheSelectionBelongsToTheNearestPage() {
    let rig = makeRig()
    fill(rig, count: 6)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    rig.controller.beginDrag()
    let gapMiddle = rig.first.rect.maxY + (rig.second.rect.minY - rig.first.rect.maxY) / 2
    let selectionMiddleY = rig.first.rect.minY + rig.controller.selection!.area.mid.y
    rig.controller.updateDrag(.translation(Vec2(0, gapMiddle - selectionMiddleY - 3)))   // 3 above the middle of the gap: page 1's side
    XCTAssertEqual(rig.controller.state.targetPage, rig.first.id)
    rig.controller.updateDrag(.translation(Vec2(0, gapMiddle - selectionMiddleY + 3)))
    XCTAssertEqual(rig.controller.state.targetPage, rig.second.id)
  }

  func testAnIdentityDropChangesNothingAndMakesNoUndoStep() {
    let rig = makeRig()
    fill(rig, count: 6)
    let before = strokes(rig)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    var queued: [() -> Void] = []
    rig.controller.schedule = { queued.append($0) }
    rig.controller.beginDrag()
    rig.controller.updateDrag(.identity)
    rig.controller.endDrag(name: "move")
    queued.removeFirst()()
    XCTAssertEqual(strokes(rig), before)
    XCTAssertEqual(rig.commands.undoCount, 0)
    XCTAssertFalse(rig.controller.state.isLifted)
    XCTAssertNotNil(rig.controller.selection)
  }

  func testEveryEntryPointFlushesAPendingDrop() {
    let rig = makeRig()
    fill(rig, count: 6)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    rig.controller.schedule = { _ in }   // the scheduled turn never comes
    rig.controller.beginDrag()
    rig.controller.updateDrag(.translation(Vec2(10, 0)))
    rig.controller.endDrag(name: "move")
    XCTAssertTrue(rig.controller.hasPendingDrop)
    XCTAssertTrue(rig.controller.copy(), "copy flushes first")
    XCTAssertFalse(rig.controller.hasPendingDrop)
    XCTAssertEqual(rig.commands.undoCount, 1)
  }

  // MARK: Delete, cut, copy, paste, duplicate

  func testDeleteIsOneStepThatRestoresIdsAndOrder() {
    let rig = makeRig()
    let made = fill(rig, count: 24)
    let before = strokes(rig)
    rig.controller.select(loop: square(0, 80, 250, 125), on: rig.first)
    XCTAssertTrue(rig.controller.delete())
    XCTAssertEqual(strokes(rig).map { $0.id }, made[6...].map { $0.id })
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertNil(rig.controller.selection)
    rig.commands.undo()
    XCTAssertEqual(strokes(rig), before)
    rig.commands.redo()
    XCTAssertEqual(strokes(rig).count, 18)
  }

  func testCopyPutsTheArchiveOnTheClipboardAndPasteMakesNewStrokesOnTopCentredOnThePoint() throws {
    let rig = makeRig()
    let made = fill(rig, count: 6)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    let box = try XCTUnwrap(rig.controller.selection).bounds
    XCTAssertTrue(rig.controller.copy())
    XCTAssertTrue(rig.clipboard.hasInk)
    XCTAssertEqual(strokes(rig).count, 6, "copy changes nothing")
    XCTAssertEqual(rig.commands.undoCount, 0)

    // Paste at the middle of page 2.
    let at = Vec2(rig.second.rect.mid.x, rig.second.rect.mid.y)
    XCTAssertTrue(rig.controller.paste(at: at))
    let pasted = strokes(rig, rig.second)
    XCTAssertEqual(pasted.count, 6)
    XCTAssertTrue(Set(pasted.map { $0.id }).isDisjoint(with: made.map { $0.id }), "new ids")
    XCTAssertEqual(rig.controller.selection?.page, rig.second.id)
    XCTAssertEqual(rig.controller.selection?.count, 6)
    let pastedBox = try XCTUnwrap(rig.controller.selection).bounds
    XCTAssertEqual(pastedBox.mid.x, rig.second.rect.width / 2, accuracy: 0.5, "centred on the point")
    XCTAssertEqual(pastedBox.mid.y, rig.second.rect.height / 2, accuracy: 0.5)
    XCTAssertEqual(pastedBox.width, box.width, accuracy: 1e-3)
    for (p, o) in zip(pasted, made) {
      XCTAssertEqual(p.nodes.count, o.nodes.count)
      XCTAssertEqual(p.color, o.color)
      XCTAssertEqual(p.nodes[0].r, o.nodes[0].r)
    }
    XCTAssertEqual(rig.commands.undoCount, 1)
    rig.commands.undo()
    XCTAssertEqual(strokes(rig, rig.second).count, 0)
    XCTAssertEqual(strokes(rig).count, 6)
    rig.commands.redo()
    XCTAssertEqual(strokes(rig, rig.second).map { $0.id }, pasted.map { $0.id }, "redo puts back the same ids")
  }

  func testCutIsCopyPlusDeleteAsOneStepAndAPasteBringsItBack() {
    let rig = makeRig()
    let made = fill(rig, count: 6)
    let before = strokes(rig)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    XCTAssertTrue(rig.controller.cut())
    XCTAssertEqual(strokes(rig).count, 0)
    XCTAssertTrue(rig.clipboard.hasInk)
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(rig.commands.nextUndoName, "cut")
    rig.commands.undo()
    XCTAssertEqual(strokes(rig), before)
    rig.commands.redo()
    XCTAssertTrue(rig.controller.paste(at: Vec2(rig.first.rect.mid.x, rig.first.rect.minY + 400)))
    XCTAssertEqual(strokes(rig).count, 6)
    XCTAssertTrue(Set(strokes(rig).map { $0.id }).isDisjoint(with: made.map { $0.id }))
  }

  func testDuplicateIsOneStepAPlacedCopyThatIsSelected() throws {
    let rig = makeRig()
    let made = fill(rig, count: 6)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    let original = try XCTUnwrap(rig.controller.selection).bounds
    XCTAssertTrue(rig.controller.duplicate())
    XCTAssertEqual(strokes(rig).count, 12)
    XCTAssertEqual(strokes(rig).prefix(6).map { $0.id }, made.map { $0.id }, "the originals stay underneath")
    let copy = try XCTUnwrap(rig.controller.selection).bounds
    XCTAssertEqual(copy.minX - original.minX, SelectionController.duplicateOffset.x, accuracy: 1e-3)
    XCTAssertEqual(copy.minY - original.minY, SelectionController.duplicateOffset.y, accuracy: 1e-3)
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(rig.commands.nextUndoName, "duplicate")
    rig.commands.undo()
    XCTAssertEqual(strokes(rig).map { $0.id }, made.map { $0.id })
  }

  func testPlacementKeepsTheBoxOnThePageWhenItFits() {
    let page = Vec2(595, 842)
    let box = Rect(x: 100, y: 100, width: 200, height: 100)
    XCTAssertEqual(SelectionController.placement(box, centre: Vec2(300, 400), page: page), Vec2(100, 250))
    XCTAssertEqual(SelectionController.placement(box, centre: Vec2(5, 5), page: page), Vec2(-100, -100), "pushed back inside: the box's top-left at the corner")
    XCTAssertEqual(SelectionController.placement(box, centre: Vec2(590, 840), page: page).x, 595 - 300, accuracy: 1e-9)
    let huge = Rect(x: 0, y: 0, width: 900, height: 100)
    XCTAssertEqual(SelectionController.placement(huge, centre: Vec2(10, 50), page: page).x, 297.5 - 450, accuracy: 1e-9, "larger than the page: centred on it")
  }

  func testPasteWithNothingOnTheClipboardDoesNothing() {
    let rig = makeRig()
    XCTAssertFalse(rig.controller.paste(at: Vec2(100, 100)))
    rig.clipboard.write(archive: Data("junk".utf8), image: nil)
    XCTAssertFalse(rig.controller.paste(at: Vec2(100, 100)), "garbage on the clipboard is not pasted")
    XCTAssertEqual(rig.commands.undoCount, 0)
  }

  // MARK: Hidden-set invariants and the layer's carry

  func testTheHiddenSetIsThePageOfTheSelectionWhileLiftedAndNothingElse() {
    let rig = makeRig()
    let made = fill(rig, count: 6)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    XCTAssertTrue(rig.controller.state.hidden(on: rig.first.id).isEmpty, "a selection shown in place hides nothing")
    let revision0 = rig.controller.state.hiddenRevision
    rig.controller.beginDrag()
    XCTAssertEqual(rig.controller.state.hidden(on: rig.first.id), Set(made.map { $0.id }))
    XCTAssertGreaterThan(rig.controller.state.hiddenRevision, revision0)
    rig.controller.cancelDrag()
    XCTAssertTrue(rig.controller.state.hidden(on: rig.first.id).isEmpty, "a cancelled drag puts everything back")
    XCTAssertFalse(rig.controller.state.isLifted)
    XCTAssertEqual(rig.commands.undoCount, 0)
    rig.controller.beginDrag()
    rig.controller.clear()
    XCTAssertTrue(rig.controller.state.hidden(on: rig.first.id).isEmpty, "clearing a lifted selection too")
  }

  func testADropKeepsTheLayersInstancesAndCarriesTheMove() {
    let rig = makeRig()
    fill(rig, count: 6)
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    var queued: [() -> Void] = []
    rig.controller.schedule = { queued.append($0) }
    let layerRevision = rig.controller.state.layerRevision
    rig.controller.beginDrag()
    let t = Similarity2D.about(Vec2(100, 100), scale: 1.5, angle: 0.2)
    rig.controller.updateDrag(t)
    rig.controller.endDrag(name: "resize")
    queued.removeFirst()()
    XCTAssertEqual(rig.controller.state.layerRevision, layerRevision, "the same strokes: the layer's buffer is not rebuilt")
    XCTAssertEqual(rig.controller.state.layerBase, t)
    // A second move composes with the first.
    rig.controller.beginDrag()
    let u = Similarity2D.translation(Vec2(5, 7))
    rig.controller.updateDrag(u)
    rig.controller.endDrag(name: "move")
    queued.removeFirst()()
    XCTAssertEqual(rig.controller.state.layerBase, t.then(u))
    rig.controller.select(loop: square(0, 0, 612, 792), on: rig.first)
    XCTAssertGreaterThan(rig.controller.state.layerRevision, layerRevision, "a new selection starts a new layer")
    XCTAssertEqual(rig.controller.state.layerBase, .identity)
  }

  // MARK: Thousands of strokes: the drop is one edit

  func testTheDropOf5000StrokesIsOneEditAndTheGridIsRebuiltLazily() throws {
    let rig = makeRig()
    var rng = SplitMix64(seed: 5)
    var made: [Stroke] = []
    for _ in 0..<10_000 {
      let x = rng.uniform(20, 577), y = rng.uniform(20, 750)   // inside a Letter page (612 x 792)
      made.append(Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.smooth((0..<7).map { node(x + Double($0) * 3, y + sin(Double($0)), 0.9) })))
    }
    rig.store.append(contentsOf: made, to: rig.first.id)
    let page = try XCTUnwrap(rig.store.strokes(on: rig.first.id))
    page.prepareGrid(pageSize: rig.first.rect.size)
    XCTAssertEqual(page.gridBuilds, 1)
    XCTAssertTrue(rig.controller.select(loop: square(0, 0, 612, 396), on: rig.first))
    let count = rig.controller.selection!.count
    XCTAssertGreaterThan(count, 4000)
    var queued: [() -> Void] = []
    rig.controller.schedule = { queued.append($0) }
    rig.controller.beginDrag()
    rig.controller.updateDrag(.translation(Vec2(12, 30)))
    rig.controller.endDrag(name: "move")
    let journal = page.journalEnd
    queued.removeFirst()()
    print("dropping \(count) of 10 000 strokes: \(String(format: "%.2f", rig.controller.statistics.dropMs)) ms (one edit through the store and one command)")
    XCTAssertEqual(page.journalEnd, journal + 1)
    XCTAssertEqual(page.count, 10_000)
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertEqual(page.gridBuilds, 1, "the grid was dropped, not rebuilt, inside the drop")
    XCTAssertEqual(page.strokeIDs(near: Rect(x: 0, y: 0, width: 620, height: 800), pageSize: rig.first.rect.size).count, 10_000)
    XCTAssertEqual(page.gridBuilds, 2, "rebuilt on next use (the idle moment)")
    let started = ProcessInfo.processInfo.systemUptime
    rig.commands.undo()
    print("undoing it: \(String(format: "%.2f", (ProcessInfo.processInfo.systemUptime - started) * 1000)) ms")
    XCTAssertEqual(page.strokes.map { $0.id }, made.map { $0.id })
  }

  // MARK: Clearing

  func testUndoOfAnotherStepAndAStrokeEndTheSelection() {
    let rig = makeRig()
    fill(rig, count: 6)
    rig.commands.perform(AddStrokeCommand(stroke: Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: [node(5, 5)]), page: rig.second.id))
    rig.controller.select(loop: square(0, 80, 300, 125), on: rig.first)
    XCTAssertNotNil(rig.controller.selection)
    rig.commands.undo()
    XCTAssertNil(rig.controller.selection, "an undo from outside the lasso drops the selection")
  }
}
