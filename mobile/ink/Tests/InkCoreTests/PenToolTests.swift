import XCTest
import simd
@testable import InkCore

/// The pen tool, commands and tool controller over a scripted camera: a stroke belongs to the page it starts on,
/// the live stroke is what pen-up commits, thickness is in page units at every zoom, undo and redo, interruptions.
final class PenToolTests: XCTestCase {
  struct Rig {
    let document: Document
    let layout: NotebookLayout
    let store: StrokeStore
    let commands: CommandStack
    let configuration: PenConfigurationStore
    let tool: PenTool
    var camera: Camera
  }

  var suites: [String] = []

  override func tearDown() {
    for name in suites { UserDefaults().removePersistentDomain(forName: name) }
    suites = []
  }

  func makeDefaults() -> UserDefaults {
    let name = "ink-test-\(UUID().uuidString)"
    suites.append(name)
    return UserDefaults(suiteName: name)!
  }

  final class CameraBox { var camera: Camera; var byTime: ((TimeInterval) -> Camera)?
    init(_ c: Camera) { camera = c } }

  func makeRig(zoom: Double? = nil, pages: Int = 2, configure: (inout PenConfiguration) -> Void = { _ in }) -> (Rig, CameraBox) {
    let document = Document(pageCount: pages)
    let layout = NotebookLayout(document: document)
    let limits = CameraLimits(layout: layout, viewport: Vec2(834, 1194))
    var camera = limits.openingCamera
    if let zoom { camera = Camera(centre: Vec2(306, 440), zoom: zoom, viewport: Vec2(834, 1194)) }
    let box = CameraBox(camera)
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let configuration = PenConfigurationStore(defaults: makeDefaults())
    var c = configuration.configuration
    configure(&c)
    configuration.configuration = c
    let environment = ToolEnvironment(store: store, commands: commands, configuration: configuration, layout: { layout }, camera: { box.byTime?($0) ?? box.camera })
    let tool = PenTool(environment)
    return (Rig(document: document, layout: layout, store: store, commands: commands, configuration: configuration, tool: tool, camera: camera), box)
  }

  /// View samples along a page path (page units on the page whose top-left is `origin` in notebook space).
  func samples(_ rig: Rig, _ camera: Camera, from: Vec2, to: Vec2, count: Int, startTime: TimeInterval = 100, origin: Vec2? = nil, force: Double = 0.25, finger: Bool = false) -> [ViewSample] {
    let origin = origin ?? rig.layout.frames[0].rect.origin
    return (0..<count).map { i in
      let t = Double(i) / Double(max(count - 1, 1))
      let page = from + (to - from) * t
      return ViewSample(position: camera.viewPoint(fromNotebook: origin + page), time: startTime + Double(i) / 240, force: finger ? 0 : force, hasForce: !finger)
    }
  }

  func draw(_ rig: Rig, _ list: [ViewSample], kind: StylusKind = .pencil) {
    let n = list.count
    rig.tool.stylusBegan(StylusBatch(kind: kind, samples: Array(list[0..<min(3, n)])))
    var i = 3
    while i < n - 1 {
      let end = min(i + 4, n - 1)
      rig.tool.stylusMoved(StylusBatch(kind: kind, samples: Array(list[i..<end])))
      i = end
    }
    rig.tool.stylusEnded(StylusBatch(kind: kind, samples: [list[n - 1]]))
  }

  // MARK: Drawing

  func testAStrokeIsLiveWhileDrawnAndOnThePageAfterPenUp() {
    let (rig, box) = makeRig()
    let list = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(400, 160), count: 120)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: Array(list[0..<10])))
    XCTAssertTrue(rig.tool.isBusy)
    XCTAssertNotNil(rig.store.live)
    XCTAssertEqual(rig.store.strokeCount(on: rig.document.pages[0].id), 0, "not in the page yet")
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: Array(list[10..<119])))
    let before = rig.store.live!.nodes
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [list[119]]))
    XCTAssertNil(rig.store.live)
    XCTAssertFalse(rig.tool.isBusy)
    let stroke = rig.store.strokes(on: rig.document.pages[0].id)!.strokes
    XCTAssertEqual(stroke.count, 1)
    // The committed stroke is the live one plus the single sample that ended it: the same nodes up to the very end.
    XCTAssertEqual(Array(stroke[0].nodes.prefix(before.count - 4)), Array(before.prefix(before.count - 4)))
    XCTAssertEqual(stroke[0].color, rig.configuration.configuration.color)
    XCTAssertTrue(rig.commands.canUndo)
  }

  func testPenUpWithNoNewSampleChangesNothing() {
    let (rig, box) = makeRig()
    let list = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(300, 120), count: 80)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: Array(list[0..<80])))
    let live = rig.store.live!.nodes
    // The end of a touch repeats the last position.
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [list[79]]))
    XCTAssertEqual(rig.store.strokes(on: rig.document.pages[0].id)!.strokes[0].nodes, live)
  }

  func testAStrokeBelongsToThePageItStartsOnAndMayRunOffItsEdge() {
    let (rig, box) = makeRig()
    // from near the bottom of page 1, down across the gap onto page 2
    let list = samples(rig, box.camera, from: Vec2(300, 750), to: Vec2(300, 850), count: 100)
    draw(rig, list)
    XCTAssertEqual(rig.store.strokeCount(on: rig.document.pages[0].id), 1)
    XCTAssertEqual(rig.store.strokeCount(on: rig.document.pages[1].id), 0)
    let nodes = rig.store.strokes(on: rig.document.pages[0].id)!.strokes[0].nodes
    XCTAssertGreaterThan(Double(nodes.last!.y), 792, "in page 1's units it continues past the page's edge (the shader clips it)")
  }

  func testAStrokeStartedInTheGapOrOffTheNotebookIsNotDrawn() {
    let (rig, box) = makeRig()
    // Page units 800...802 are the middle of the 18-unit gap under page 1 (the page ends at 792, the next one starts at 810).
    let list = samples(rig, box.camera, from: Vec2(300, 800), to: Vec2(320, 802), count: 20)
    draw(rig, list)
    XCTAssertEqual(rig.store.totalStrokeCount, 0)
    XCTAssertNil(rig.store.live)
    XCTAssertFalse(rig.commands.canUndo)
  }

  func testThicknessIsTheSameOnThePageAtEveryZoom() {
    var middle: [Float] = []
    for zoom in [1.4, 3.0, 8.4] {
      let (rig, box) = makeRig(zoom: zoom) { $0.thickness = 3; $0.pressureSensitivity = 0.5; $0.tipSharpness = 0.2 }
      // The same page path, always: a 120-unit line, drawn at the speed that suits the zoom.
      let origin = rig.layout.frames[0].rect.origin
      box.camera = Camera(centre: origin + Vec2(150, 100), zoom: zoom, viewport: Vec2(834, 1194))
      let list = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(200, 100), count: 200)
      draw(rig, list)
      let nodes = rig.store.strokes(on: rig.document.pages[0].id)!.strokes[0].nodes
      middle.append(nodes[nodes.count / 2].r)
    }
    XCTAssertEqual(middle[0], middle[1], accuracy: 0.02)
    XCTAssertEqual(middle[0], middle[2], accuracy: 0.02)
    XCTAssertEqual(Double(middle[0]), 1.5 * ForceResponseCurve(sensitivity: 0.5).widthFactor(PressureInput(force: 0.25, hasForce: true)), accuracy: 0.05)
  }

  func testSamplesAreMappedThroughTheCameraOfTheirOwnTime() {
    let (rig, box) = makeRig()
    let origin = rig.layout.frames[0].rect.origin
    let first = box.camera
    let moved = Camera(centre: first.centre + Vec2(0, 50), zoom: first.zoom, viewport: first.viewport)
    box.byTime = { $0 < 100.5 ? first : moved }
    let view = first.viewPoint(fromNotebook: origin + Vec2(200, 300))
    // The same view position at two times, 50 units of page scroll apart.
    let a = ViewSample(position: view, time: 100.0, force: 0.25, hasForce: true)
    let b = ViewSample(position: view + Vec2(1, 0), time: 100.9, force: 0.25, hasForce: true)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [a]))
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [b]))
    let nodes = rig.store.strokes(on: rig.document.pages[0].id)!.strokes[0].nodes
    XCTAssertEqual(Double(nodes[0].y), 300, accuracy: 1e-3)
    XCTAssertEqual(Double(nodes.last!.y), 300 + 50, accuracy: 1e-3, "the page had moved under the pen: the second sample lands 50 units lower on it")
  }

  func testPredictedSamplesAreAProvisionalTailNeverCommitted() {
    let (rig, box) = makeRig()
    let list = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(300, 100), count: 100)
    let ahead = samples(rig, box.camera, from: Vec2(300, 100), to: Vec2(330, 100), count: 4, startTime: 100.5)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: Array(list[0..<50])))
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: Array(list[50..<99]), predicted: ahead))
    let withTail = rig.store.live!.nodes
    XCTAssertGreaterThan(Double(withTail.last!.x), 300 + 20, "the live line runs to the predicted point")
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [], predicted: []))
    XCTAssertLessThan(Double(rig.store.live!.nodes.last!.x), 300 - 1, "the next batch replaced the tail")
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [], predicted: ahead))
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [list[99]]))
    let committed = rig.store.strokes(on: rig.document.pages[0].id)!.strokes[0].nodes
    XCTAssertLessThan(Double(committed.last!.x), 300 + 1, "pen-up commits what was drawn, not what was predicted")
  }

  func testALateForceRedrawsTheLiveStroke() {
    let (rig, box) = makeRig { $0.pressureSensitivity = 1 }
    var list = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(200, 100), count: 30)
    list[29].force = 0
    list[29].estimationIndex = 5
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: list))
    let before = rig.store.live!.nodes.last!.r
    rig.tool.stylusForceUpdated(estimationIndex: 5, force: 0.5)
    XCTAssertGreaterThan(rig.store.live!.nodes.last!.r, before)
  }

  // MARK: Interruptions

  func testInterruptedStrokesAreCommittedWithWhatTheyHave() {
    for reason in [InterruptReason.appResigned, .toolChanged, .systemCancelled, .secondFinger] {
      let (rig, box) = makeRig()
      let list = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(300, 140), count: 60)
      rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: list))
      rig.tool.stylusCancelled(reason)
      XCTAssertEqual(rig.store.strokeCount(on: rig.document.pages[0].id), 1, "\(reason)")
      XCTAssertNil(rig.store.live)
      XCTAssertTrue(rig.commands.canUndo)
    }
  }

  func testTheFirstFingerOfAPinchLeavesNoMark() {
    let (rig, box) = makeRig()
    let touch = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(100.5, 100), count: 3, finger: true)
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: touch))
    rig.tool.stylusCancelled(.secondFinger)
    XCTAssertEqual(rig.store.totalStrokeCount, 0)
    XCTAssertNil(rig.store.live)
    XCTAssertFalse(rig.commands.canUndo)

    // A finger that had been writing for a while keeps what it wrote.
    let writing = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(200, 100), count: 60, finger: true)
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: writing))
    rig.tool.stylusCancelled(.secondFinger)
    XCTAssertEqual(rig.store.totalStrokeCount, 1)
  }

  func testEndingWithoutABeginAndEmptyBatchesAreHarmless() {
    let (rig, _) = makeRig()
    rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: []))
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: []))
    rig.tool.stylusCancelled(.appResigned)
    rig.tool.stylusForceUpdated(estimationIndex: 1, force: 0.3)
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: []))
    XCTAssertFalse(rig.tool.isBusy)
    XCTAssertEqual(rig.store.totalStrokeCount, 0)
  }

  // MARK: Undo and redo

  func testUndoRedoAddedStrokesAndANewStrokeClearsRedo() {
    let (rig, box) = makeRig()
    let page = rig.document.pages[0].id
    draw(rig, samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(300, 100), count: 60))
    draw(rig, samples(rig, box.camera, from: Vec2(100, 200), to: Vec2(300, 200), count: 60, startTime: 200))
    let both = rig.store.strokes(on: page)!.strokes
    XCTAssertEqual(both.count, 2)
    XCTAssertEqual(rig.commands.nextUndoName, "stroke")

    XCTAssertTrue(rig.commands.undo())
    XCTAssertEqual(rig.store.strokes(on: page)!.strokes, [both[0]])
    XCTAssertTrue(rig.commands.canRedo)
    XCTAssertTrue(rig.commands.redo())
    XCTAssertEqual(rig.store.strokes(on: page)!.strokes, both, "redo brings back the same stroke, same id")

    XCTAssertTrue(rig.commands.undo())
    draw(rig, samples(rig, box.camera, from: Vec2(100, 300), to: Vec2(300, 300), count: 60, startTime: 300))
    XCTAssertFalse(rig.commands.canRedo, "a new stroke ends the redo history")
    XCTAssertEqual(rig.store.strokeCount(on: page), 2)
    while rig.commands.undo() {}
    XCTAssertEqual(rig.store.strokeCount(on: page), 0)
    XCTAssertFalse(rig.commands.undo())
  }

  func testTheUndoStackIsBounded() {
    let store = StrokeStore()
    let stack = CommandStack(store: store, limit: 3)
    let page = PageID()
    for i in 0..<5 { stack.perform(AddStrokeCommand(stroke: Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0), nodes: [StrokeNode(x: Float(i), y: 0, r: 1)]), page: page)) }
    XCTAssertEqual(stack.undoCount, 3)
    stack.clear()
    XCTAssertFalse(stack.canUndo)
  }

  func testObserversHearAboutTheStack() {
    final class Spy: CommandStackObserver { var n = 0; func commandStackDidChange(_ stack: CommandStack) { n += 1 } }
    let store = StrokeStore()
    let stack = CommandStack(store: store)
    let spy = Spy()
    stack.observers.add(spy)
    stack.perform(AddStrokeCommand(stroke: Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0), nodes: [StrokeNode(x: 0, y: 0, r: 1)]), page: PageID()))
    stack.undo()
    stack.redo()
    XCTAssertEqual(spy.n, 3)
  }

  // MARK: The tool controller

  func testTheControllerForwardsToTheActiveToolAndSwitchingFinishesTheStroke() {
    final class Other: Tool {
      let identifier: ToolID = "other"
      var isBusy = false
      var began = 0
      func stylusBegan(_ batch: StylusBatch) { began += 1 }
      func stylusMoved(_ batch: StylusBatch) {}
      func stylusEnded(_ batch: StylusBatch) {}
      func stylusCancelled(_ reason: InterruptReason) {}
      func stylusForceUpdated(estimationIndex: Int, force: Double) {}
    }
    final class Spy: ToolControllerObserver { var selected = 0; func toolControllerDidSelect(_ controller: ToolController) { selected += 1 } }
    let (rig, box) = makeRig()
    let other = Other()
    let controller = ToolController(tools: [rig.tool, other], initial: "pen")
    let spy = Spy()
    controller.observers.add(spy)
    XCTAssertEqual(controller.active.identifier, "pen")
    let list = samples(rig, box.camera, from: Vec2(100, 100), to: Vec2(300, 100), count: 60)
    controller.stylusBegan(StylusBatch(kind: .pencil, samples: list))
    XCTAssertTrue(controller.isBusy)
    controller.select("other")
    XCTAssertEqual(rig.store.strokeCount(on: rig.document.pages[0].id), 1, "the pen's stroke was committed when the tool changed")
    XCTAssertEqual(spy.selected, 1)
    controller.stylusBegan(StylusBatch(kind: .pencil, samples: list))
    XCTAssertEqual(other.began, 1)
    controller.select("nonexistent")
    XCTAssertEqual(controller.active.identifier, "other")
    XCTAssertEqual(controller.identifiers, ["other", "pen"])
  }

  func testTheFactoryMakesThePenTheEraserAndTheLasso() {
    let (rig, box) = makeRig()
    _ = box
    let environment = ToolEnvironment(store: rig.store, commands: rig.commands, configuration: rig.configuration, layout: { rig.layout }, camera: { _ in rig.camera })
    XCTAssertEqual(ToolFactory.makeTools(environment).map { $0.identifier }, ["pen", "eraser", "lasso"])
  }
}
