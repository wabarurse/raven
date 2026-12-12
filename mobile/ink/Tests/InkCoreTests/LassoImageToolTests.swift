import XCTest
import simd
@testable import InkCore

/// The lasso tool and pictures: a touch that lands on a picture selects it and moves it in one gesture (a finger or the Pencil), a tap on it
/// selects it, ink written over it does not change that, a loop still starts on empty paper, a pinch that lands on a picture selects nothing.
final class LassoImageToolTests: XCTestCase {
  final class CameraBox { var camera: Camera
    init(_ c: Camera) { camera = c } }

  struct Rig {
    let layout: NotebookLayout
    let strokes: StrokeStore
    let images: ImageStore
    let commands: CommandStack
    let controller: SelectionController
    let tool: LassoTool
    var first: PageFrame { layout.frames[0] }
    var queued: LassoToolTests.Queued
  }

  func makeRig() -> (Rig, CameraBox) {
    let layout = NotebookLayout(document: Document(pageCount: 2))
    let box = CameraBox(Camera(centre: Vec2(306, 440), zoom: 1.4, viewport: Vec2(834, 1194)))
    let strokes = StrokeStore()
    var counter: UInt64 = 100
    let images = ImageStore(makeID: { counter += 1; return counter })
    let content = NotebookContent(strokes: strokes, images: images)
    let commands = CommandStack(content: content)
    let controller = SelectionController(content: content, commands: commands, layout: { layout }, clipboard: MemoryClipboard())
    let queued = LassoToolTests.Queued()
    controller.schedule = { queued.work.append($0) }
    let environment = ToolEnvironment(
      store: strokes, commands: commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-lasso-image-\(UUID().uuidString)")!),
      layout: { layout }, camera: { _ in box.camera }, cursor: ToolCursor(), selection: controller)
    let tool = ToolFactory.makeTools(environment).first { $0.identifier == .lasso } as! LassoTool
    return (Rig(layout: layout, strokes: strokes, images: images, commands: commands, controller: controller, tool: tool, queued: queued), box)
  }

  func asset(_ n: UInt8 = 1) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  /// An image 200 x 100 units with its middle at (x, y).
  @discardableResult
  func addImage(_ rig: Rig, x: Double = 300, y: Double = 300) -> ImageItem {
    let item = ImageItem(id: rig.images.makeImageID(), asset: asset(), pixelWidth: 400, pixelHeight: 200, center: Vec2(x, y), width: 200)
    rig.images.append([item], to: rig.first.id)
    return item
  }

  func view(_ rig: Rig, _ box: CameraBox, _ p: Vec2) -> Vec2 { box.camera.viewPoint(fromNotebook: rig.first.rect.origin + p) }
  func sample(_ rig: Rig, _ box: CameraBox, _ p: Vec2, t: TimeInterval) -> ViewSample { ViewSample(position: view(rig, box, p), time: t) }
  func images(_ rig: Rig) -> [ImageItem] { rig.images.images(on: rig.first.id) }

  func drag(_ rig: Rig, _ box: CameraBox, from a: Vec2, to b: Vec2, kind: StylusKind, steps: Int = 10, t0: TimeInterval = 20, end: Bool = true) {
    rig.tool.stylusBegan(StylusBatch(kind: kind, samples: [sample(rig, box, a, t: t0)]))
    for k in 1...steps {
      rig.tool.stylusMoved(StylusBatch(kind: kind, samples: [sample(rig, box, a + (b - a) * (Double(k) / Double(steps)), t: t0 + Double(k) * 0.01)]))
    }
    if end { rig.tool.stylusEnded(StylusBatch(kind: kind, samples: [sample(rig, box, b, t: t0 + Double(steps + 1) * 0.01)])) }
  }

  func testATouchDownOnAnUnselectedPictureAndADragSelectsAndMovesItInOneGestureAndOneUndoStep() throws {
    for kind in [StylusKind.pencil, .finger] {
      let (rig, box) = makeRig()
      let image = addImage(rig)
      XCTAssertNil(rig.controller.selection)
      drag(rig, box, from: Vec2(300, 300), to: Vec2(360, 380), kind: kind)
      XCTAssertEqual(rig.controller.selection?.imageCount, 1, "\(kind): selected")
      rig.queued.run()
      let moved = try XCTUnwrap(images(rig).first)
      XCTAssertEqual(moved.asset, image.asset)
      XCTAssertEqual(moved.center.x, 360, accuracy: 1e-6, "\(kind): moved by the drag")
      XCTAssertEqual(moved.center.y, 380, accuracy: 1e-6)
      XCTAssertEqual(rig.commands.undoCount, 1, "\(kind): one step")
      rig.commands.undo()
      XCTAssertEqual(images(rig).first?.center, Vec2(300, 300), "\(kind): undone in one step")
    }
  }

  func testATapOnAPictureSelectsItWithItsOutlineAndTheSecondTapBringsTheMenu() throws {
    let (rig, box) = makeRig()
    addImage(rig)
    drag(rig, box, from: Vec2(250, 280), to: Vec2(250, 280), kind: .finger, steps: 1)
    let selection = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(selection.imageCount, 1)
    XCTAssertEqual(selection.outline.count, 4, "the picture's own outline")
    XCTAssertEqual(selection.area, Rect(x: 200, y: 250, width: 200, height: 100))
    XCTAssertFalse(rig.controller.state.menuVisible, "selecting is no menu")
    drag(rig, box, from: Vec2(250, 280), to: Vec2(250, 280), kind: .finger, steps: 1, t0: 30)
    XCTAssertTrue(rig.controller.state.menuVisible, "a tap inside the selected picture brings the native menu")
    XCTAssertEqual(rig.commands.undoCount, 0, "a tap moves nothing")
  }

  func testInkWrittenOverAPictureDoesNotChangeWhatATapPicks() {
    let (rig, box) = makeRig()
    addImage(rig)
    rig.strokes.append(Stroke(id: rig.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(240, 300), radius: 2), to: StrokeNode(Vec2(360, 300), radius: 2))), to: rig.first.id)
    drag(rig, box, from: Vec2(300, 300), to: Vec2(300, 300), kind: .pencil, steps: 1)
    XCTAssertEqual(rig.controller.selection?.imageCount, 1, "the picture is selected ...")
    XCTAssertEqual(rig.controller.selection?.strokeSets.count ?? 0, 0, "... and not the ink over it: a loop picks ink")
  }

  func testALoopStartedOnEmptyPaperStillSelectsAndOneAroundThePictureTakesPictureAndInk() throws {
    let (rig, box) = makeRig()
    addImage(rig)
    rig.strokes.append(Stroke(id: rig.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(Vec2(240, 300), radius: 2), to: StrokeNode(Vec2(360, 300), radius: 2))), to: rig.first.id)
    var points: [Vec2] = []
    let corners = [Vec2(150, 200), Vec2(450, 200), Vec2(450, 400), Vec2(150, 400)]
    for i in 0..<4 { for k in 0..<12 { points.append(corners[i] + (corners[(i + 1) % 4] - corners[i]) * (Double(k) / 12)) } }
    rig.tool.stylusBegan(StylusBatch(kind: .pencil, samples: [sample(rig, box, points[0], t: 10)]))
    for (n, p) in points.dropFirst().enumerated() { rig.tool.stylusMoved(StylusBatch(kind: .pencil, samples: [sample(rig, box, p, t: 10 + Double(n + 1) * 0.01)])) }
    rig.tool.stylusEnded(StylusBatch(kind: .pencil, samples: [sample(rig, box, points[0], t: 11)]))
    let selection = try XCTUnwrap(rig.controller.selection)
    XCTAssertEqual(selection.imageCount, 1)
    XCTAssertEqual(selection.strokeSets.count, 1, "a loop picks the ink with the picture")
  }

  func testTheTouchesClaimIsTheSelectionsAndAPicturesNotEmptyPaper() {
    let (rig, box) = makeRig()
    addImage(rig)
    XCTAssertTrue(rig.tool.claimsTouch(atView: view(rig, box, Vec2(300, 300)), time: 5), "a finger on a picture is the lasso's even in pencil-only mode")
    XCTAssertFalse(rig.tool.claimsTouch(atView: view(rig, box, Vec2(300, 650)), time: 5), "empty paper pans")
  }

  func testAPinchWhoseFirstFingerLandsOnAPictureSelectsNothing() {
    let (rig, box) = makeRig()
    addImage(rig)
    rig.tool.stylusBegan(StylusBatch(kind: .finger, samples: [sample(rig, box, Vec2(300, 300), t: 20)]))
    rig.tool.stylusCancelled(.secondFinger)
    XCTAssertNil(rig.controller.selection, "the picture was never picked: the second finger made it a pinch")
    XCTAssertFalse(rig.tool.isBusy)
  }

  /// The first finger of a pinch drifted past the slop before the second landed (review: 12 points in 0.12 s on the simulator picked the
  /// picture, moved it and left an undo step): the pinch puts the picture back where it was, unselected, with nothing to undo.
  func testAPinchWhoseFirstFingerDriftedOnAPictureLeavesItWhereItWasUnselected() throws {
    let (rig, box) = makeRig()
    let image = addImage(rig)
    drag(rig, box, from: Vec2(300, 300), to: Vec2(320, 300), kind: .finger, end: false)
    XCTAssertEqual(rig.controller.selection?.imageCount, 1, "the drift picked it up")
    rig.tool.stylusCancelled(.secondFinger)
    rig.queued.run()
    XCTAssertNil(rig.controller.selection, "a pinch selects nothing")
    XCTAssertEqual(images(rig).first?.center, image.center, "and moves nothing")
    XCTAssertEqual(rig.commands.undoCount, 0)
    XCTAssertFalse(rig.tool.isBusy)
  }

  func testATouchOnAnotherPictureWhileOneIsSelectedPicksThatOne() throws {
    let (rig, box) = makeRig()
    addImage(rig, x: 200, y: 200)
    let second = addImage(rig, x: 300, y: 600)
    drag(rig, box, from: Vec2(200, 200), to: Vec2(200, 200), kind: .finger, steps: 1)
    drag(rig, box, from: Vec2(300, 600), to: Vec2(300, 640), kind: .finger, t0: 40)
    rig.queued.run()
    XCTAssertEqual(rig.controller.selection?.imageCount, 1)
    XCTAssertEqual(images(rig).last?.id, second.id)
    XCTAssertEqual(images(rig).last?.center, Vec2(300, 640))
    XCTAssertEqual(images(rig).first?.center, Vec2(200, 200), "the other picture stayed")
  }

  func testAPictureGrabbedAtACornerOfItsSelectionResizesNotMoves() throws {
    let (rig, box) = makeRig()
    addImage(rig)
    drag(rig, box, from: Vec2(300, 300), to: Vec2(300, 300), kind: .finger, steps: 1)
    let area = try XCTUnwrap(rig.controller.selection).area
    drag(rig, box, from: Vec2(area.maxX, area.maxY), to: Vec2(area.minX + (area.maxX - area.minX) * 1.5, area.minY + (area.maxY - area.minY) * 1.5), kind: .pencil, t0: 40)
    rig.queued.run()
    XCTAssertEqual(rig.commands.nextUndoName, "resize")
    XCTAssertEqual(try XCTUnwrap(images(rig).first).width, 300, accuracy: 1e-3)
  }
}
