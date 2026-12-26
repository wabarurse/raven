import XCTest
import simd
@testable import InkCore

/// A paste makes the copy the selection, and a selection is the lasso's: whichever tool was in hand when the user pasted, the next touch
/// on the copy drags it (it must not draw, erase or pan), the original stays, and the drag is one undo step. The rig is the app's wiring:
/// strokes and pictures in one notebook, the tools from the factory, started on the pen like every notebook is.
final class PasteThenDragTests: XCTestCase {
  override func setUp() { continueAfterFailure = true }

  enum Content: String, CaseIterable { case strokes, pictures, mixed }

  final class Camera0 { var camera = Camera(centre: Vec2(306, 440), zoom: 1.4, viewport: Vec2(834, 1194)) }

  struct Rig {
    let layout: NotebookLayout
    let strokes: StrokeStore
    let images: ImageStore
    let commands: CommandStack
    let controller: SelectionController
    let tools: ToolController
    let camera: Camera0
    let queued: Queued
    var first: PageFrame { layout.frames[0] }
    var second: PageFrame { layout.frames[1] }
  }

  final class Queued { var work: [() -> Void] = []
    func run() { let w = work; work.removeAll(); w.forEach { $0() } } }

  func makeRig(starting tool: ToolID) -> Rig {
    let layout = NotebookLayout(document: Document(pageCount: 2))
    let strokes = StrokeStore()
    var counter: UInt64 = 100
    let images = ImageStore(makeID: { counter += 1; return counter })
    let content = NotebookContent(strokes: strokes, images: images)
    let commands = CommandStack(content: content)
    let controller = SelectionController(content: content, commands: commands, layout: { layout }, clipboard: MemoryClipboard())
    let queued = Queued()
    controller.schedule = { queued.work.append($0) }
    let camera = Camera0()
    let environment = ToolEnvironment(
      store: strokes, commands: commands, configuration: PenConfigurationStore(defaults: UserDefaults(suiteName: "ink-paste-\(UUID().uuidString)")!),
      layout: { layout }, camera: { _ in camera.camera }, selection: controller)
    let tools = ToolController(tools: ToolFactory.makeTools(environment), initial: tool)
    tools.keepLassoInHand(whileSelecting: controller.state)
    return Rig(layout: layout, strokes: strokes, images: images, commands: commands, controller: controller, tools: tools, camera: camera, queued: queued)
  }

  func asset() -> AssetID { AssetID(bytes: [UInt8](repeating: 1, count: 32))! }

  /// What a loop round the first page's top-left area holds: two strokes, a picture, or both. Returns the area's loop.
  func fill(_ rig: Rig, _ content: Content) -> [Vec2] {
    if content != .pictures {
      for row in 0..<2 {
        let y = Float(120 + row * 40)
        rig.strokes.append(Stroke(id: rig.strokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(x: 100, y: y, r: 1.5), to: StrokeNode(x: 220, y: y + 10, r: 1.5))), to: rig.first.id)
      }
    }
    if content != .strokes {
      rig.images.append([ImageItem(id: rig.images.makeImageID(), asset: asset(), pixelWidth: 400, pixelHeight: 200, center: Vec2(160, 160), width: 140)], to: rig.first.id)
    }
    return [Vec2(60, 60), Vec2(280, 60), Vec2(280, 260), Vec2(60, 260)]
  }

  func view(_ rig: Rig, _ page: PageFrame, _ p: Vec2) -> Vec2 { rig.camera.camera.viewPoint(fromNotebook: page.rect.origin + p) }

  /// One finger or Pencil touch from `a` to `b` (page units of `page`), through the tool in hand.
  func drag(_ rig: Rig, on page: PageFrame, from a: Vec2, to b: Vec2, kind: StylusKind, t0: TimeInterval = 100) {
    let sample = { (p: Vec2, t: TimeInterval) in ViewSample(position: self.view(rig, page, p), time: t) }
    rig.tools.stylusBegan(StylusBatch(kind: kind, samples: [sample(a, t0)]))
    for k in 1...20 { rig.tools.stylusMoved(StylusBatch(kind: kind, samples: [sample(a + (b - a) * (Double(k) / 20), t0 + Double(k) * 0.01)])) }
    rig.tools.stylusEnded(StylusBatch(kind: kind, samples: [sample(b, t0 + 0.3)]))
  }

  /// Everything on `page`, as plain values: the strokes' nodes by id and the pictures' centres by id.
  func snapshot(_ rig: Rig, _ page: PageFrame) -> (strokes: [StrokeID: [StrokeNode]], pictures: [UInt64: Vec2]) {
    var s: [StrokeID: [StrokeNode]] = [:]
    for stroke in rig.strokes.strokes(on: page.id)?.strokes ?? [] { s[stroke.id] = stroke.nodes }
    var p: [UInt64: Vec2] = [:]
    for image in rig.images.images(on: page.id) { p[image.id.raw] = image.center }
    return (s, p)
  }

  // MARK: The table

  /// Paste (the menu's route, `paste(at:)`), then drag the copy from its middle: for every tool in hand, kind of content, page and touch.
  func testAPastedCopyIsDraggedByTheNextTouchWhicheverToolWasInHandAndTheOriginalStays() {
    for tool in [ToolID.lasso, .pen, .eraser] {
      for content in Content.allCases {
        for onSecondPage in [false, true] {
          for (kind, zoom) in [(StylusKind.finger, 1.4), (.pencil, 1.4), (.finger, 0.9), (.pencil, 5.0)] {
            let label = "\(tool) in hand, \(content), \(onSecondPage ? "another page" : "same page"), \(kind), zoom \(zoom)"
            let rig = makeRig(starting: .lasso)
            rig.camera.camera = Camera(centre: Vec2(306, 440), zoom: zoom, viewport: Vec2(834, 1194))
            let loop = fill(rig, content)
            XCTAssertTrue(rig.controller.select(loop: loop, on: rig.first), label)
            XCTAssertTrue(rig.controller.copy(), label)
            rig.controller.clear()
            rig.tools.select(tool)   // the notebook the user pastes into has this tool in hand (a new tab starts on the pen)
            let before = snapshot(rig, rig.first)
            let page = onSecondPage ? rig.second : rig.first
            let at = Vec2(300, 520)
            XCTAssertTrue(rig.controller.paste(at: page.rect.origin + at), label)
            rig.camera.camera = Camera(centre: page.rect.origin + at, zoom: zoom, viewport: Vec2(834, 1194))   // the copy is in view
            XCTAssertEqual(rig.tools.active.identifier, .lasso, "the pasted selection puts the lasso in hand (\(label))")
            guard let pasted = rig.controller.selection else { XCTFail("no selection after the paste (\(label))"); continue }
            let undoAfterPaste = rig.commands.undoCount

            let from = pasted.area.mid
            let by = Vec2(-40, -90)
            drag(rig, on: page, from: from, to: from + by, kind: kind)
            rig.queued.run()

            XCTAssertEqual(rig.commands.undoCount, undoAfterPaste + 1, "the drag is one undo step (\(label))")
            XCTAssertEqual(rig.strokes.strokeCount(on: rig.first.id) + rig.strokes.strokeCount(on: rig.second.id), content == .pictures ? 0 : 4, "nothing was drawn or lost (\(label))")
            guard let moved = rig.controller.selection else { XCTFail("no selection after the drag (\(label))"); continue }
            XCTAssertEqual(moved.area.mid.x, from.x + by.x, accuracy: 1e-3, "the selection followed the touch (\(label))")
            XCTAssertEqual(moved.area.mid.y, from.y + by.y, accuracy: 1e-3, label)
            let original = snapshot(rig, rig.first)
            if !onSecondPage {
              for (id, nodes) in before.strokes { XCTAssertEqual(original.strokes[id], nodes, "the original stroke stayed (\(label))") }
              for (id, centre) in before.pictures { XCTAssertEqual(original.pictures[id], centre, "the original picture stayed (\(label))") }
            } else {
              XCTAssertEqual(original.strokes, before.strokes, label)
              XCTAssertEqual(original.pictures, before.pictures, label)
            }
            rig.commands.undo()
            XCTAssertEqual(rig.commands.undoCount, undoAfterPaste, "one undo took the move back, not the paste (\(label))")
          }
        }
      }
    }
  }

  // MARK: Twice, undo and redo, and the other actions

  /// Paste twice with the pen in hand: the second copy is the selection and the drag moves it alone; undo takes the move back, redo does it
  /// again, and the first copy and the original never moved.
  func testPastingTwiceDraggingTheSecondAndUndoAndRedo() throws {
    let rig = makeRig(starting: .lasso)
    let loop = fill(rig, .mixed)
    XCTAssertTrue(rig.controller.select(loop: loop, on: rig.first))
    XCTAssertTrue(rig.controller.copy())
    rig.controller.clear()
    rig.tools.select(.pen)
    XCTAssertTrue(rig.controller.paste(at: rig.first.rect.origin + Vec2(150, 500)))
    let firstCopy = try XCTUnwrap(rig.controller.selection)
    rig.tools.select(.pen)   // the selection goes with the lasso; the user is back on the pen
    XCTAssertNil(rig.controller.selection)
    XCTAssertTrue(rig.controller.paste(at: rig.first.rect.origin + Vec2(420, 500)))
    XCTAssertEqual(rig.tools.active.identifier, .lasso)
    let secondCopy = try XCTUnwrap(rig.controller.selection)
    XCTAssertNotEqual(firstCopy.sets.flatMap { $0.rawIDs }, secondCopy.sets.flatMap { $0.rawIDs })
    let still = snapshot(rig, rig.first)
    let from = secondCopy.area.mid
    drag(rig, on: rig.first, from: from, to: from + Vec2(0, -200), kind: .finger)
    rig.queued.run()
    let moved = snapshot(rig, rig.first)
    let secondIDs = Set(secondCopy.strokeSets.flatMap { $0.strokes.map { $0.id } })
    for (id, nodes) in still.strokes where !secondIDs.contains(id) { XCTAssertEqual(moved.strokes[id], nodes, "the original and the first copy stayed") }
    let afterDrag = rig.commands.undoCount
    rig.commands.undo()
    XCTAssertEqual(snapshot(rig, rig.first).strokes, still.strokes, "undo puts the second copy back where it was pasted")
    XCTAssertEqual(snapshot(rig, rig.first).pictures, still.pictures)
    rig.commands.redo()
    XCTAssertEqual(rig.commands.undoCount, afterDrag)
    XCTAssertEqual(snapshot(rig, rig.first).strokes, moved.strokes, "redo moves it again")
    XCTAssertEqual(snapshot(rig, rig.first).pictures, moved.pictures)
  }

  /// With the pen in hand at paste time the copy is resized by its corner handle, duplicated and deleted like any lassoed selection.
  func testAPastedCopyIsResizedDuplicatedAndDeletedLikeALassoedOne() throws {
    let rig = makeRig(starting: .lasso)
    let loop = fill(rig, .mixed)
    XCTAssertTrue(rig.controller.select(loop: loop, on: rig.first))
    XCTAssertTrue(rig.controller.copy())
    rig.controller.clear()
    rig.tools.select(.pen)
    XCTAssertTrue(rig.controller.paste(at: rig.first.rect.origin + Vec2(300, 520)))
    let pasted = try XCTUnwrap(rig.controller.selection)
    let box = pasted.area
    let corner = Vec2(box.maxX, box.maxY)   // the bottom-right handle: grown about the top-left corner
    drag(rig, on: rig.first, from: corner, to: corner + Vec2(box.width / 2, box.height / 2), kind: .finger)
    rig.queued.run()
    let grown = try XCTUnwrap(rig.controller.selection).area
    XCTAssertEqual(grown.width, box.width * 1.5, accuracy: 0.5, "a corner drag resizes the copy")
    XCTAssertEqual(grown.minX, box.minX, accuracy: 0.5)
    XCTAssertTrue(rig.controller.duplicate())
    XCTAssertEqual(rig.controller.selection?.count, pasted.count)
    XCTAssertTrue(rig.controller.delete())
    XCTAssertNil(rig.controller.selection)
    XCTAssertEqual(rig.strokes.strokeCount(on: rig.first.id), 4, "the original and the resized copy are left: the duplicate was deleted")
  }
}
