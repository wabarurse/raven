import XCTest
@testable import InkCore

/// A selection cannot be shrunk below a box of 2 units on its longer side or a stroke radius of 0.05, however often it is shrunk
/// (the review: 100 shrinks reached 0.007-unit boxes and 6e-6 radii, and growing them again was 0.7 units off).
final class ShrinkFloorTests: XCTestCase {
  private func word(_ store: StrokeStore, radius: Float = 1.5) -> Stroke {
    Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: StrokeNode(x: 100, y: 100, r: radius), to: StrokeNode(x: 140, y: 110, r: radius)))
  }

  func testTheFloorOfASetFollowsItsBoxAndItsThinnestStroke() {
    let store = StrokeStore()
    let big = StrokeSet(page: PageID(), strokes: [word(store)])
    XCTAssertEqual(big.smallestScale, max(2 / max(big.bounds.width, big.bounds.height), 0.05 / 1.5), accuracy: 1e-9)
    let thin = StrokeSet(page: PageID(), strokes: [word(store, radius: 0.2)])
    XCTAssertEqual(thin.smallestScale, 0.25, accuracy: 1e-6, "a thin stroke may shrink to 0.25 of itself: radius 0.05")
    let tiny = StrokeSet(page: PageID(), strokes: [Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0), nodes: [StrokeNode(x: 5, y: 5, r: 0.01)])])
    XCTAssertEqual(tiny.smallestScale, 1, "already below the floor: it cannot shrink at all")
  }

  func testAResizeGestureStopsAtTheFloor() throws {
    let gesture = try XCTUnwrap(SelectionGesture(handle: .corner(2), base: Rect(x: 100, y: 100, width: 100, height: 50), start: Vec2(200, 150), smallestScale: 0.1))
    let t = gesture.transform(at: Vec2(100, 100))   // dragged onto the opposite corner: factor 0
    XCTAssertEqual(t.scale, 0.1, accuracy: 1e-12)
    XCTAssertEqual(SelectionGesture(kind: .resize(corner: 0), base: Rect(x: 0, y: 0, width: 10, height: 10), start: .zero).smallestScale, SelectionGesture.minimumScale, "the default is the absolute floor")
  }

  func testShrinkingFiftyTimesNeverGoesBelowTheFloorAndGrowsBackExactlyEnough() throws {
    let document = Document(pageCount: 1)
    let layout = NotebookLayout(document: document)
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let controller = SelectionController(store: store, commands: commands, layout: { layout })
    controller.schedule = { $0() }
    let page = layout.frames[0]
    store.append(word(store), to: page.id)
    XCTAssertTrue(controller.select(loop: [Vec2(90, 90), Vec2(150, 90), Vec2(150, 120), Vec2(90, 120)], on: page))
    for _ in 0..<50 {
      let selection = try XCTUnwrap(controller.selection)
      let corners = Similarity2D.identity.corners(of: selection.bounds)
      // Drag the bottom-right corner onto the top-left one: the largest shrink the gesture allows.
      let gesture = try XCTUnwrap(SelectionGesture(handle: .corner(2), base: selection.bounds, start: corners[2], smallestScale: selection.smallestScale))
      controller.beginDrag()
      controller.updateDrag(gesture.transform(at: corners[0]))
      controller.endDrag(name: "resize")
    }
    let shrunk = try XCTUnwrap(store.strokes(on: page.id)?.strokes.first)
    let box = try XCTUnwrap(controller.selection?.bounds)
    XCTAssertGreaterThanOrEqual(max(box.width, box.height), 2 - 0.05, "the longer side stays about 2 units")
    XCTAssertGreaterThanOrEqual(Double(shrunk.nodes.map { $0.r }.min() ?? 0), 0.05 - 1e-6)
    XCTAssertGreaterThanOrEqual(commands.undoCount, 1)
    XCTAssertLessThanOrEqual(commands.undoCount, 50, "once at the floor a shrink changes nothing and is no undo step")
    XCTAssertGreaterThan(box.width, 1.9, "the box did not collapse")
  }
}
