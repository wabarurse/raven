import XCTest
import simd
@testable import InkCore

/// The eraser tool over a scripted camera: erasing at touch-down, along the swept path, in page units at every zoom, one undo
/// step per gesture with the exact strokes back, the ring, the modes, the cost on a page of thousands of strokes.
final class EraserToolTests: XCTestCase {
  struct Rig {
    let document: Document
    let layout: NotebookLayout
    let store: StrokeStore
    let commands: CommandStack
    let eraser: EraserConfigurationStore
    let cursor: ToolCursor
    let statistics: EraserStatistics
    let tool: EraserTool
    let controller: ToolController
    var origin: Vec2 { layout.frames[0].rect.origin }
  }

  final class CameraBox { var camera: Camera
    init(_ c: Camera) { camera = c } }

  func makeRig(zoom: Double? = nil, pages: Int = 2, size: Double = 20, mode: EraserMode = .precise) -> (Rig, CameraBox) {
    let document = Document(pageCount: pages)
    let layout = NotebookLayout(document: document)
    let limits = CameraLimits(layout: layout, viewport: Vec2(834, 1194))
    var camera = limits.openingCamera
    if let zoom { camera = Camera(centre: Vec2(306, 440), zoom: zoom, viewport: Vec2(834, 1194)) }
    let box = CameraBox(camera)
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let pen = PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-eraser-test-\(UUID().uuidString)")!)
    let eraser = EraserConfigurationStore()
    eraser.configuration = EraserConfiguration(size: size, mode: mode)
    let cursor = ToolCursor()
    let statistics = EraserStatistics()
    let environment = ToolEnvironment(
      store: store, commands: commands, configuration: pen, layout: { layout }, camera: { _ in box.camera }, eraser: eraser, cursor: cursor,
      eraserStatistics: statistics)
    let tools = ToolFactory.makeTools(environment)
    let controller = ToolController(tools: tools, initial: "eraser")
    return (Rig(document: document, layout: layout, store: store, commands: commands, eraser: eraser, cursor: cursor, statistics: statistics, tool: tools.compactMap { $0 as? EraserTool }[0], controller: controller), box)
  }

  /// A view sample at page point `p` of page 1.
  func sample(_ rig: Rig, _ box: CameraBox, _ p: Vec2, t: TimeInterval = 100) -> ViewSample {
    ViewSample(position: box.camera.viewPoint(fromNotebook: rig.origin + p), time: t, force: 0.3, hasForce: true)
  }

  func node(_ x: Double, _ y: Double, _ r: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  /// Horizontal lines every 40 units from y = 100, x 50...450, 2 units thick, on page 1; vertical ones every 50 for crossing.
  func fillLines(_ rig: Rig, colors: [UInt32] = [0xFFFFFF]) -> [Stroke] {
    var made: [Stroke] = []
    var y = 100.0
    var k = 0
    while y < 500 {
      made.append(Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: colors[k % colors.count]), nodes: StrokeChain.line(from: node(50, y, 1), to: node(450, y, 1))))
      y += 40
      k += 1
    }
    rig.store.append(contentsOf: made, to: rig.document.pages[0].id)
    return made
  }

  func page(_ rig: Rig) -> PageStrokes { rig.store.strokes(on: rig.document.pages[0].id)! }

  // MARK: Touch-down, sweep, predicted samples

  func testATapErasesAtTouchDownWithoutAnyMove() {
    let (rig, box) = makeRig()
    let lines = fillLines(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    XCTAssertTrue(rig.tool.isBusy)
    XCTAssertEqual(page(rig).count, lines.count + 1, "the first line is cut in two before the eraser moved")
    XCTAssertNil(page(rig).index(of: lines[0].id), "the original went")
    let ring = try? XCTUnwrap(rig.cursor.ring, "the ring is up at touch-down")
    XCTAssertEqual(ring?.centre.x ?? 0, rig.origin.x + 250, accuracy: 1e-9)
    XCTAssertEqual(ring?.centre.y ?? 0, rig.origin.y + 100, accuracy: 1e-9)
    XCTAssertEqual(ring?.radius, 10, "half the size, in page units")
    XCTAssertEqual(rig.commands.undoCount, 0, "the step is made at lift")
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100), t: 100.1)]))
    XCTAssertNil(rig.cursor.ring, "and goes at lift")
    XCTAssertEqual(rig.commands.undoCount, 1)
  }

  func testPredictedSamplesDoNotErase() {
    let (rig, box) = makeRig()
    let lines = fillLines(rig)
    let batch = StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))], predicted: [sample(rig, box, Vec2(250, 140), t: 100.01), sample(rig, box, Vec2(250, 180), t: 100.02)])
    rig.tool.stylusBegan(batch)
    XCTAssertEqual(page(rig).count, lines.count + 1, "only the line under the real sample was cut")
    XCTAssertNotNil(page(rig).index(of: lines[1].id))
    XCTAssertNotNil(page(rig).index(of: lines[2].id))
    XCTAssertEqual(rig.cursor.ring?.centre.y ?? 0, rig.origin.y + 100, accuracy: 1e-9, "the ring stays on the real sample")
    rig.tool.stylusCancelled(.systemCancelled)
  }

  func testAFastMoveErasesEverythingBetweenTwoSamples() {
    let (rig, box) = makeRig(size: 12)
    let lines = fillLines(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 80))]))
    XCTAssertEqual(page(rig).count, lines.count, "nothing under the first sample")
    // 400 units in one step: the capsule, not two discs.
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 480), t: 100.004)]))
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 480), t: 100.008)]))
    XCTAssertEqual(page(rig).count, lines.count * 2, "every line the path crossed is in two pieces: no gaps")
    XCTAssertTrue(lines.allSatisfy { page(rig).index(of: $0.id) == nil })
  }

  func testSamplesOfOneBatchAreErasedInOneEditSoPiecesAppearWhenTheStrokeGoes() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    class Spy: StrokeStoreObserver {
      var changes: [StrokeChange] = []
      func strokeStore(_ store: StrokeStore, page: PageID, didChange change: StrokeChange) { changes.append(change) }
    }
    let spy = Spy()
    rig.store.observers.add(spy)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: (0..<6).map { sample(rig, box, Vec2(100 + Double($0) * 30, 100 + Double($0) * 40), t: 100 + Double($0) / 240) }))
    XCTAssertEqual(spy.changes.count, 1, "one notification for the whole frame's samples")
    if case .spliced(let removed, let inserted) = spy.changes[0] { XCTAssertGreaterThan(removed, 3); XCTAssertEqual(inserted, 2 * removed) } else { XCTFail("a splice") }
    rig.tool.stylusCancelled(.systemCancelled)
  }

  // MARK: Page units

  func testTheSizeIsInPageUnitsAtEveryZoom() {
    var gaps: [Double] = []
    for factor in [1.0, 2.0, 6.0] {
      let limits = CameraLimits(layout: NotebookLayout(document: Document(pageCount: 2)), viewport: Vec2(834, 1194))
      let (rig, box) = makeRig(zoom: limits.fitZoom * factor, size: 20)
      let line = fillLines(rig)[0]
      box.camera = Camera(centre: Vec2(306, 100), zoom: limits.fitZoom * factor, viewport: Vec2(834, 1194))
      rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
      XCTAssertEqual(rig.cursor.ring?.radius, 10, "the ring's radius is the same number of page units at zoom x\(factor)")
      let pieces = page(rig).strokes.filter { $0.id != line.id && $0.bounds!.minY < 110 && $0.bounds!.maxY > 90 }
      XCTAssertEqual(pieces.count, 2)
      gaps.append(pieces.map { Double($0.nodes[0].x) }.max()! - pieces.map { Double($0.nodes.last!.x) }.min()!)
      rig.tool.stylusCancelled(.systemCancelled)
    }
    XCTAssertEqual(gaps[0], 22, accuracy: 0.6, "the gap is 2 (R + r) = 22 page units")
    XCTAssertEqual(gaps[1], gaps[0], accuracy: 0.05)
    XCTAssertEqual(gaps[2], gaps[0], accuracy: 0.05)
  }

  // MARK: Undo, redo

  func testOneUndoStepPerGestureRestoresTheExactStrokesIdsAndZOrder() {
    let (rig, box) = makeRig()
    let lines = fillLines(rig, colors: [0xFFFFFF, 0xFF6B5E, 0x56B8FF])
    let before = page(rig).strokes
    let notebookBefore = rig.store.strokes(on: rig.document.pages[0].id)!.strokes.map { $0.id }
    var t = 100.0
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(100, 90), t: t)]))
    for i in 1..<40 {   // a wiggling path over every line, in batches of three samples
      t += 0.004
      let y = 90 + Double(i) * 10
      rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [
        sample(rig, box, Vec2(100 + Double(i) * 8, y), t: t), sample(rig, box, Vec2(110 + Double(i) * 8, y + 3), t: t + 0.001), sample(rig, box, Vec2(120 + Double(i) * 8, y + 5), t: t + 0.002),
      ]))
    }
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(450, 490), t: t + 0.01)]))
    XCTAssertEqual(rig.commands.undoCount, 1, "one step for the whole gesture")
    XCTAssertNotEqual(page(rig).strokes, before)
    XCTAssertGreaterThan(page(rig).count, lines.count, "lines were cut")
    let erased = page(rig).strokes

    XCTAssertTrue(rig.commands.undo())
    XCTAssertEqual(page(rig).strokes, before, "the exact strokes: ids, nodes, colours, order")
    XCTAssertEqual(page(rig).strokes.map { $0.id }, notebookBefore)
    for (i, s) in before.enumerated() { XCTAssertEqual(page(rig).index(of: s.id), i) }
    XCTAssertTrue(rig.commands.redo())
    XCTAssertEqual(page(rig).strokes, erased, "redo gives the erased page again, the same pieces with the same ids")
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertTrue(rig.commands.undo())
    XCTAssertEqual(page(rig).strokes, before)
  }

  /// A long gesture makes an edit in every frame; undo and redo apply one folded edit per page, whatever the number of frames,
  /// and give back exactly the strokes (ids, nodes, colours, z-order) before and after the gesture. Randomised over gestures that
  /// cross the page edge, scrub the same place (pieces of pieces) and sweep fast.
  func testALongGestureUndoesAndRedoesAsOneFoldedEditPerPage() {
    for seed in 1...12 {
      let (rig, box) = makeRig(size: Double(6 + seed * 3))
      let pages = rig.document.pages.map { $0.id }
      let second = rig.layout.frames[1].rect.origin - rig.origin
      SampleContent.fillWithHandwriting(page: rig.document.pages[0], count: 1500, seed: UInt64(seed), store: rig.store)
      SampleContent.fillWithHandwriting(page: rig.document.pages[1], count: 800, seed: UInt64(seed + 100), store: rig.store)
      let before = pages.map { rig.store.strokes(on: $0)!.strokes }
      var rng = SplitMix64(seed: UInt64(seed))
      var t = 10.0
      var p = Vec2(rng.uniform(50, 500), second.y - rng.uniform(5, 60))
      rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, p, t: t)]))
      for k in 0..<300 {
        t += 1.0 / 120
        // Scrub back and forth over the page edge, now and then a fast jump.
        let jump = k % 37 == 0 ? 60.0 : 4.0
        p = Vec2(min(max(p.x + rng.uniform(-jump, jump), 10), 580), min(max(p.y + rng.uniform(-jump, jump), second.y - 120), second.y + 120))
        rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, p, t: t)]))
      }
      rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: []))
      let after = pages.map { rig.store.strokes(on: $0)!.strokes }
      XCTAssertNotEqual(before, after, "seed \(seed): the gesture erased something")
      XCTAssertEqual(rig.commands.undoCount, 1)
      let journal = pages.map { rig.store.strokes(on: $0)!.journalEnd }
      XCTAssertTrue(rig.commands.undo())
      XCTAssertEqual(pages.map { rig.store.strokes(on: $0)!.strokes }, before, "seed \(seed): undo gives back the exact strokes")
      let undoEdits = zip(pages, journal).map { rig.store.strokes(on: $0.0)!.journalEnd - $0.1 }
      XCTAssertTrue(undoEdits.allSatisfy { $0 <= 1 }, "seed \(seed): one edit per page on undo, not one per frame (\(undoEdits))")
      XCTAssertTrue(rig.commands.redo())
      XCTAssertEqual(pages.map { rig.store.strokes(on: $0)!.strokes }, after, "seed \(seed): redo gives back the erased page")
      XCTAssertTrue(rig.commands.undo())
      XCTAssertEqual(pages.map { rig.store.strokes(on: $0)!.strokes }, before)
    }
  }

  func testAGestureThatErasedNothingIsNotAnUndoStep() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 60))]))
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 60), t: 100.1)]))
    XCTAssertEqual(rig.commands.undoCount, 0)
  }

  func testAPencilGestureIsKeptWhenInterrupted() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    rig.tool.stylusCancelled(.appResigned)
    XCTAssertEqual(rig.commands.undoCount, 1, "an interrupted Pencil gesture keeps what it erased")
    XCTAssertNil(rig.cursor.ring)
  }

  // MARK: The first finger of a pinch

  func testAFingerHoldsItsEraseBackUntilItIsMoreThanThePinchFinger() {
    let (rig, box) = makeRig()
    let lines = fillLines(rig)
    let before = page(rig).strokes
    let journalBefore = rig.store.strokes(on: rig.document.pages[0].id)!.journalEnd
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250, 100), t: 100)]))
    XCTAssertEqual(page(rig).strokes, before, "the finger's erase waits: no cut at touch-down")
    XCTAssertNotNil(rig.cursor.ring, "the ring shows at touch-down all the same")
    rig.tool.stylusCancelled(.secondFinger)
    XCTAssertEqual(page(rig).strokes, before, "the first finger of a pinch: nothing was ever cut, so nothing is restored")
    XCTAssertEqual(rig.store.strokes(on: rig.document.pages[0].id)!.journalEnd, journalBefore, "no edit was made and none undone")
    XCTAssertEqual(rig.commands.undoCount, 0)
    XCTAssertNil(rig.cursor.ring)
    XCTAssertEqual(lines.count, page(rig).count)
  }

  func testATapErasesAtLiftAndALongPressAtFifteenHundredthsOfASecond() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    let count = page(rig).count
    // A tap: down, up 80 ms later without moving.
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250, 100), t: 100)]))
    XCTAssertEqual(page(rig).count, count)
    rig.tool.stylusEnded(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250, 100), t: 100.08)]))
    XCTAssertEqual(page(rig).count, count + 1, "the tap erased at lift (the stroke is cut in two)")
    XCTAssertEqual(rig.commands.undoCount, 1)

    // A resting finger: the scheduled release erases it without any event.
    var scheduled: [(TimeInterval, () -> Void)] = []
    let environment = ToolEnvironment(
      store: rig.store, commands: rig.commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-eraser-hold-\(UUID().uuidString)")!),
      layout: { rig.layout }, camera: { _ in box.camera }, eraser: rig.eraser, cursor: rig.cursor, eraserStatistics: rig.statistics)
    var held = environment
    held.schedule = { delay, work in scheduled.append((delay, work)) }
    let tool = EraserTool(held)
    let now = page(rig).count
    tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250, 140), t: 200)]))
    XCTAssertEqual(page(rig).count, now, "nothing yet")
    XCTAssertEqual(scheduled.count, 1)
    XCTAssertEqual(scheduled[0].0, PenTool.accidentalDuration, accuracy: 0.02, "the release is at 0.15 s")
    scheduled[0].1()
    XCTAssertEqual(page(rig).count, now + 1, "a finger that rests erases when the 0.15 s are up")
    tool.stylusEnded(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250, 140), t: 201)]))
    XCTAssertEqual(rig.commands.undoCount, 2, "one undo step for the press")
  }

  func testAFingerThatMovesThreePointsErasesTheWholePathIncludingTheStart() {
    let (rig, box) = makeRig(size: 10)
    _ = fillLines(rig)
    let count = page(rig).count
    // Down at x = 250 on the line y = 100, then 1 pt right (still held), then 6 pt right in the same batch.
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250, 100), t: 100)]))
    rig.tool.stylusMoved(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(250.5, 100), t: 100.01)]))
    XCTAssertEqual(page(rig).count, count, "half a unit is under the 3-point slop")
    rig.tool.stylusMoved(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(260, 100), t: 100.02)]))
    XCTAssertGreaterThan(page(rig).count, count, "past 3 points the kept path is erased at once")
    // The ink between the start and the end of the path is gone: no piece lies across x = 250...260 on the line.
    for s in page(rig).strokes where abs(Double(s.nodes[0].y) - 100) < 3 {
      for n in s.nodes { XCTAssertFalse(n.x > 247 && n.x < 263 && abs(n.y - 100) < 1, "ink is left on the swept path at x = \(n.x)") }
    }
    rig.tool.stylusEnded(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(260, 100), t: 100.03)]))
    XCTAssertEqual(rig.commands.undoCount, 1)
  }

  func testAPencilErasesAtTouchDownWithNoHold() {
    let (rig, box) = makeRig()
    let lines = fillLines(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    XCTAssertEqual(page(rig).count, lines.count + 1, "the Pencil's erase is at once")
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100), t: 100.05)]))
  }

  /// The owner's rule (step 4): the eraser erases at touch-down. The finger's hold must never reach the Pencil: a still tap, a press that
  /// rests and the first batch of a drag all cut in the touch-down batch, and no deadline is ever scheduled for a Pencil gesture.
  func testThePencilNeverHoldsBackAStillTapARestingPressOrADrag() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    var scheduled = 0
    var environment = ToolEnvironment(
      store: rig.store, commands: rig.commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-eraser-pencil-\(UUID().uuidString)")!),
      layout: { rig.layout }, camera: { _ in box.camera }, eraser: rig.eraser, cursor: rig.cursor, eraserStatistics: rig.statistics)
    environment.schedule = { _, _ in scheduled += 1 }
    let tool = EraserTool(environment)
    for (k, y) in [100.0, 140.0, 180.0].enumerated() {
      let count = page(rig).count
      let t0 = 100.0 + Double(k)
      tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, y), t: t0)]))
      XCTAssertEqual(page(rig).count, count + 1, "gesture \(k): cut in the touch-down batch, before any move, lift or deadline")
      XCTAssertNotNil(rig.cursor.ring)
      switch k {
      case 0: tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, y), t: t0 + 0.03)]))
      case 1: tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, y), t: t0 + 0.5)]))
        tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, y), t: t0 + 0.6)]))
      default: tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(251, y), t: t0 + 0.008)]))
        tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(252, y), t: t0 + 0.016)]))
      }
    }
    XCTAssertEqual(scheduled, 0, "a Pencil gesture never asks for a deadline")
    XCTAssertEqual(rig.commands.undoCount, 3)
  }

  // MARK: Stroke mode, statistics, tools

  func testStrokeModeRemovesWholeStrokesAndCountsThem() {
    let (rig, box) = makeRig(size: 10, mode: .stroke)
    let lines = fillLines(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 150), t: 100.01)]))
    XCTAssertEqual(page(rig).count, lines.count - 2, "the two lines it passed are gone whole, in the frame they were touched")
    let s = rig.statistics.snapshot
    XCTAssertEqual(s.removed, 2)
    XCTAssertEqual(s.cut, 0)
    XCTAssertEqual(s.fragments, 0)
    XCTAssertEqual(s.batches, 2)
    XCTAssertGreaterThan(s.candidatesTotal, 0)
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 150), t: 100.02)]))
    XCTAssertTrue(rig.commands.undo())
    XCTAssertEqual(page(rig).strokes, lines)
  }

  func testPreciseModeStatistics() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 145), t: 100.01)]))
    let s = rig.statistics.snapshot
    XCTAssertEqual(s.cut, 2)
    XCTAssertEqual(s.fragments, 4)
    XCTAssertEqual(s.removed, 0)
    XCTAssertGreaterThan(s.cpuMs, 0)
    XCTAssertGreaterThanOrEqual(s.worstCpuMs, s.cpuMs)
    rig.tool.stylusCancelled(.systemCancelled)
    // A new gesture starts the numbers again.
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 60))]))
    XCTAssertEqual(rig.statistics.snapshot.batches, 1)
    XCTAssertEqual(rig.statistics.snapshot.cut, 0)
    rig.tool.stylusCancelled(.systemCancelled)
  }

  func testErasingCrossesFromOnePageToTheNext() {
    let (rig, box) = makeRig(size: 30)
    let first = Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(50, 780, 1), to: node(450, 780, 1)))
    let second = Stroke(id: rig.store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(50, 10, 1), to: node(450, 10, 1)))
    rig.store.append(first, to: rig.document.pages[0].id)
    rig.store.append(second, to: rig.document.pages[1].id)
    // From page 1's bottom (12 units above its edge at 792) into page 2's top (the gap between pages is 18 units).
    let gapY = rig.layout.frames[1].rect.origin.y - rig.layout.frames[0].rect.origin.y
    func at(_ y: Double, t: TimeInterval) -> ViewSample {
      ViewSample(position: box.camera.viewPoint(fromNotebook: rig.origin + Vec2(250, y)), time: t, force: 0.3, hasForce: true)
    }
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [at(780, t: 100)]))
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [at(gapY + 10, t: 100.01)]))
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [at(gapY + 10, t: 100.02)]))
    XCTAssertEqual(rig.store.strokeCount(on: rig.document.pages[0].id), 2)
    XCTAssertEqual(rig.store.strokeCount(on: rig.document.pages[1].id), 2)
    XCTAssertEqual(rig.commands.undoCount, 1)
    rig.commands.undo()
    XCTAssertEqual(rig.store.strokes(on: rig.document.pages[0].id)?.strokes, [first])
    XCTAssertEqual(rig.store.strokes(on: rig.document.pages[1].id)?.strokes, [second])
  }

  func testTheEraserIsATool() {
    let (rig, _) = makeRig()
    XCTAssertEqual(rig.controller.identifiers, ["eraser", "lasso", "pen"])
    XCTAssertEqual(rig.controller.active.identifier, "eraser")
    rig.controller.select("pen")
    XCTAssertEqual(rig.controller.previousIdentifier, "eraser")
    rig.controller.selectPrevious()
    XCTAssertEqual(rig.controller.active.identifier, "eraser")
    rig.controller.toggle("eraser", fallback: "pen")
    XCTAssertEqual(rig.controller.active.identifier, "pen", "toggling the eraser while it is active goes back")
    rig.controller.toggle("eraser", fallback: "pen")
    XCTAssertEqual(rig.controller.active.identifier, "eraser")
    rig.controller.toggle("eraser", fallback: "pen")
    XCTAssertEqual(rig.controller.active.identifier, "pen")
  }

  func testThePencilShortcutsFollowTheSystemsPreferredAction() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    rig.controller.select("pen")
    rig.controller.perform(.switchEraser)
    XCTAssertEqual(rig.controller.active.identifier, "eraser", "a double tap with 'switch to eraser' picks the eraser up")
    rig.controller.perform(.switchEraser)
    XCTAssertEqual(rig.controller.active.identifier, "pen", "and puts the pen back on the next one")
    rig.controller.perform(.switchPrevious)
    XCTAssertEqual(rig.controller.active.identifier, "eraser", "'switch to previous' goes back and forth")
    rig.controller.perform(.ignore)
    XCTAssertEqual(rig.controller.active.identifier, "eraser", "any other action is the system's")
    rig.controller.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    rig.controller.perform(.switchEraser)
    XCTAssertEqual(rig.controller.active.identifier, "eraser", "a tap mid-stroke changes nothing")
    rig.controller.stylusCancelled(.systemCancelled)
  }

  func testSwitchingToolsFinishesTheGestureInProgress() {
    let (rig, box) = makeRig()
    _ = fillLines(rig)
    rig.controller.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    XCTAssertTrue(rig.controller.isBusy)
    rig.controller.select("pen")
    XCTAssertFalse(rig.controller.isBusy)
    XCTAssertEqual(rig.commands.undoCount, 1)
    XCTAssertNil(rig.cursor.ring)
  }

  // MARK: Auto deselect

  /// An erase of the first line at page (250, 100): down, a move, and either the lift or a cancel.
  private func erase(_ sink: StylusInputSink, _ rig: Rig, _ box: CameraBox, lift: Bool) {
    sink.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(250, 100))]))
    sink.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(260, 100), t: 100.05)]))
    XCTAssertEqual(rig.controller.active.identifier, "eraser", "never switched mid-gesture")
    if lift { sink.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(270, 100), t: 100.1)])) } else { sink.stylusCancelled(.secondFinger) }
  }

  func testTheToolBeforeTheEraserComesBackWhenAnEraseEndsNotWhenItIsCancelled() {
    for (before, autoDeselect, lift, expected) in [("pen", true, true, "pen"), ("lasso", true, true, "lasso"), ("pen", false, true, "eraser"), ("pen", true, false, "eraser")] as [(ToolID, Bool, Bool, ToolID)] {
      let (rig, box) = makeRig()
      let lines = fillLines(rig)
      rig.eraser.configuration.autoDeselect = autoDeselect
      rig.controller.select(before)
      rig.controller.select("eraser")
      erase(EraserAutoDeselect(tools: rig.controller, eraser: rig.eraser), rig, box, lift: lift)
      XCTAssertEqual(rig.controller.active.identifier, expected, "\(before), auto deselect \(autoDeselect), lift \(lift)")
      XCTAssertNil(rig.cursor.ring)
      XCTAssertEqual(rig.commands.undoCount, 1, "the erase is committed either way")
      if expected == before && lift {
        XCTAssertEqual(rig.controller.previousIdentifier, "eraser", "a Pencil double tap still goes to the eraser")
        rig.commands.undo()
        XCTAssertEqual(page(rig).strokes, lines, "one undo brings the ink back")
      }
    }
  }

  func testAnEraserFromAnOldInstallKeepsItsSizeAndModeAndGetsAutoDeselectOn() {
    let defaults = UserDefaults(suiteName: "ink-eraser-old-\(UUID().uuidString)")!
    defaults.set(Data(#"{"size":40,"mode":"stroke"}"#.utf8), forKey: EraserConfigurationStore.defaultsKey)
    XCTAssertEqual(EraserConfigurationStore(defaults: defaults).configuration, EraserConfiguration(size: 40, mode: .stroke, autoDeselect: true))
  }

  // MARK: Configuration

  func testTheConfigurationIsSanitizedPersistedAndObserved() {
    let name = "ink-eraser-config-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: name) }
    let defaults = UserDefaults(suiteName: name)!
    let store = EraserConfigurationStore(defaults: defaults)
    XCTAssertEqual(store.configuration, .default)
    XCTAssertEqual(EraserConfiguration.default.mode, .precise, "precise is the default")
    final class Spy: EraserConfigurationObserver { var count = 0; func eraserConfigurationDidChange(_ store: EraserConfigurationStore) { count += 1 } }
    let spy = Spy()
    store.observers.add(spy)
    store.configuration.size = 1000
    XCTAssertEqual(store.configuration.size, 150, "clamped into the range")
    store.configuration.mode = .stroke
    XCTAssertEqual(spy.count, 2)
    store.configuration.mode = .stroke
    XCTAssertEqual(spy.count, 2, "no change, no notification")
    let again = EraserConfigurationStore(defaults: defaults)
    XCTAssertEqual(again.configuration, EraserConfiguration(size: 150, mode: .stroke), "it survives a relaunch")
    XCTAssertEqual(EraserConfiguration(size: .nan, mode: .precise).sanitized.size, 18)
    XCTAssertEqual(EraserConfiguration(size: 20, mode: .precise).radius, 10)
    XCTAssertEqual(EraserConfiguration.sizeScale.value(at: 0), 3, accuracy: 1e-9)
    XCTAssertEqual(EraserConfiguration.sizeScale.value(at: 1), 150, accuracy: 1e-9)
  }

  func testTheCursorOnlyTellsObserversWhenItChanges() {
    final class Spy: ToolCursorObserver { var count = 0; func toolCursorDidChange(_ cursor: ToolCursor) { count += 1 } }
    let cursor = ToolCursor()
    let spy = Spy()
    cursor.observers.add(spy)
    cursor.hide()
    XCTAssertEqual(spy.count, 0)
    cursor.show(centre: Vec2(1, 2), radius: 3)
    cursor.show(centre: Vec2(1, 2), radius: 3)
    cursor.show(centre: Vec2(2, 2), radius: 3)
    cursor.hide()
    XCTAssertEqual(spy.count, 3)
    XCTAssertNil(cursor.ring)
  }

  // MARK: Cost

  func testABatchOnAPageOfTenThousandStrokesCostsWellUnderAMillisecond() {
    let (rig, box) = makeRig(size: 24)
    let page = rig.document.pages[0]
    SampleContent.fillWithHandwriting(page: page, count: 10_000, seed: 3, store: rig.store)
    XCTAssertEqual(rig.store.strokeCount(on: page.id), 10_000)
    // Warm the grid once (a page that has never been queried builds it on first use; that is the one-time cost the first tap pays).
    _ = rig.store.strokes(on: page.id)!.strokeIDs(near: Rect(x: 0, y: 0, width: 5, height: 5), pageSize: page.size)
    var t = 100.0
    var worst = 0.0
    var total = 0.0
    var batches = 0
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(40, 60), t: t)]))
    for row in 0..<12 {
      let y = 60 + Double(row) * 60
      for step in 0..<40 {
        t += 1.0 / 120
        let x = row % 2 == 0 ? 40 + Double(step) * 13 : 540 - Double(step) * 13
        let samples = [sample(rig, box, Vec2(x, y), t: t), sample(rig, box, Vec2(x + (row % 2 == 0 ? 6 : -6), y + 2), t: t + 0.004)]
        let started = ProcessInfo.processInfo.systemUptime
        rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: samples))
        let spent = (ProcessInfo.processInfo.systemUptime - started) * 1000
        worst = max(worst, spent)
        total += spent
        batches += 1
      }
    }
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, Vec2(300, 700), t: t + 0.01)]))
    let mean = total / Double(batches)
    let s = rig.statistics.snapshot
    print("eraser on 10 000 strokes: mean \(mean) ms, worst \(worst) ms per batch; cut \(s.cut), fragments \(s.fragments), candidates/batch \(Double(s.candidatesTotal) / Double(s.batches))")
    XCTAssertLessThan(mean, 1.0, "the plan's budget: under 1 ms per batch on a page of 10 000 strokes")
    XCTAssertGreaterThan(s.cut, 100, "the sweep really cut strokes")
    XCTAssertEqual(rig.commands.undoCount, 1)
    let undone = ProcessInfo.processInfo.systemUptime
    XCTAssertTrue(rig.commands.undo())
    print("undo of that gesture (\(batches) frames): \((ProcessInfo.processInfo.systemUptime - undone) * 1000) ms")
    XCTAssertEqual(rig.store.strokeCount(on: page.id), 10_000)
  }
}
