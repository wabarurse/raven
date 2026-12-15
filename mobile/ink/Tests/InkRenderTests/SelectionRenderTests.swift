import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// The selection layer, on the GPU: a lifted selection with the identity transform is the page's own picture, with a transform it is
/// the strokes moved on the CPU, hidden strokes draw nothing, the drop changes no pixel and rebuilds nothing, and a picture of a region
/// is the page as the screen draws it.
final class SelectionRenderTests: XCTestCase {
  let pageSize = Vec2(100, 100)
  lazy var page = Page(size: pageSize, paper: PaperTemplate.blank.makePaper())

  func makeContext() throws -> MetalContext {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    return try MetalContext()
  }

  func curve(_ store: StrokeStore, from a: Vec2, to b: Vec2, grey: UInt32, radius: Double = 2, bend: Double = 6) -> Stroke {
    var points: [StrokeNode] = []
    for k in 0...6 {
      let t = Double(k) / 6
      points.append(StrokeNode(Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t + bend * sin(t * .pi)), radius: radius))
    }
    return Stroke(id: store.makeStrokeID(), color: InkColor(hex: grey << 16 | grey << 8 | grey), nodes: StrokeChain.smooth(points))
  }

  /// Background strokes under, then the strokes to be selected on top of them (so the lifted picture has the same z-order).
  func content(_ store: StrokeStore) -> (background: [Stroke], selected: [Stroke]) {
    var rng = SplitMix64(seed: 14)
    let background = (0..<30).map { i in curve(store, from: Vec2(rng.uniform(5, 95), rng.uniform(5, 95)), to: Vec2(rng.uniform(5, 95), rng.uniform(5, 95)), grey: UInt32(70 + i * 5), radius: rng.uniform(0.8, 2)) }
    let selected = (0..<8).map { i in curve(store, from: Vec2(20 + Double(i) * 4, 30), to: Vec2(30 + Double(i) * 4, 60), grey: 255, radius: 1.6, bend: 5) }
    store.append(contentsOf: background + selected, to: page.id)
    return (background, selected)
  }

  func select(_ state: SelectionState, _ strokes: [Stroke]) {
    state.select(Selection(page: page.id, sets: [StrokeSet(page: page.id, strokes: strokes)]))
  }

  func assertSame(_ a: RenderHarness.Image, _ b: RenderHarness.Image, _ what: String, tolerance: Int = 0, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.size, b.size, file: file, line: line)
    var worst = 0, count = 0
    for i in 0..<a.bytes.count where abs(Int(a.bytes[i]) - Int(b.bytes[i])) > tolerance {
      worst = max(worst, abs(Int(a.bytes[i]) - Int(b.bytes[i])))
      count += 1
    }
    XCTAssertEqual(count, 0, "\(what): \(count) bytes differ, worst by \(worst)", file: file, line: line)
  }

  func testALiftedSelectionWithTheIdentityIsThePagesOwnPictureBitForBit() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let (_, selected) = content(store)
    let state = SelectionState()
    let resources = try StrokeRenderResources(context: context, store: store)
    resources.selection = state
    select(state, selected)
    let shown = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    XCTAssertEqual(resources.selectionLayerInstances, 0, "a selection shown in place builds nothing until the idle moment")
    XCTAssertTrue(resources.prepareSelectionLayer())
    XCTAssertGreaterThan(resources.selectionLayerInstances, 0)

    state.lift()
    state.move(to: .identity, target: page.id, offset: .zero)
    let lifted = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    assertSame(lifted, shown, "the frame the selection lifts is the frame before it, pixel for pixel")
    XCTAssertEqual(resources.rebuildCount, 1)
    XCTAssertEqual(resources.selectionLayerBuilds, 1)

    state.select(Selection(page: page.id, sets: state.selection!.sets))   // dropped back, nothing moved
    let back = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    assertSame(back, shown, "and the frame it drops back")
  }

  func testATransformedLayerIsTheStrokesTransformedOnTheCPU() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let (background, selected) = content(store)
    let state = SelectionState()
    let resources = try StrokeRenderResources(context: context, store: store)
    resources.selection = state
    select(state, selected)
    state.lift()
    let t = Similarity2D.about(Vec2(50, 50), scale: 1.3, angle: 0.4).then(.translation(Vec2(6, -4)))
    state.move(to: t, target: page.id, offset: .zero)
    let lifted = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)

    // The reference: a store whose strokes are the moved ones, drawn from scratch with no selection at all.
    let reference = StrokeStore()
    reference.append(contentsOf: background + selected.map { $0.transformed(by: t) }, to: page.id)
    let expected = try RenderHarness.render(context: context, store: reference, page: page, pixelsPerUnit: 4)
    assertSame(lifted, expected, "GPU transform equals the CPU transform", tolerance: 2)
    // And the radii really scaled: the ink is 1.3 times as thick (a probe across a stroke's width at a node of the middle of the first).
    let bigger = selected[0].transformed(by: t)
    XCTAssertEqual(bigger.nodes[2].r, selected[0].nodes[2].r * 1.3, accuracy: 1e-5)
  }

  func testHiddenStrokesDrawNothingOnTheirPage() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let (background, selected) = content(store)
    let state = SelectionState()
    let resources = try StrokeRenderResources(context: context, store: store)
    resources.selection = state
    select(state, selected)
    state.lift()
    state.move(to: .translation(Vec2(5000, 5000)), target: page.id, offset: .zero)   // far off the page: the layer draws nothing visible
    let lifted = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    let without = StrokeStore()
    without.append(contentsOf: background, to: page.id)
    let expected = try RenderHarness.render(context: context, store: without, page: page, pixelsPerUnit: 4)
    assertSame(lifted, expected, "the page without its lifted strokes", tolerance: 0)
    XCTAssertEqual(store.strokeCount(on: page.id), 38, "and the store still holds every stroke")
  }

  func testTheDropChangesNoPixelBuildsNothingAndUndoRestoresThePictureExactly() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let commands = CommandStack(store: store)
    let layout = NotebookLayout(pages: [page])
    let controller = SelectionController(store: store, commands: commands, layout: { layout })
    controller.schedule = { $0() }   // the commit runs at once: the frame after it is the one under test
    let (_, selected) = content(store)
    let resources = try StrokeRenderResources(context: context, store: store)
    resources.selection = controller.state
    select(controller.state, selected)
    let before = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    resources.prepareSelectionLayer()

    controller.beginDrag()
    let t = Similarity2D.about(Vec2(40, 45), scale: 0.8, angle: -0.25).then(.translation(Vec2(14, 9)))
    controller.updateDrag(t)
    let dragging = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    controller.endDrag(name: "move")   // commits at once
    XCTAssertFalse(controller.state.isLifted)
    XCTAssertEqual(commands.undoCount, 1)
    let dropped = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    assertSame(dropped, dragging, "the frame after the drop is the frame before it (the strokes baked in Float against moved in float32 on the GPU)", tolerance: 2)
    XCTAssertEqual(resources.rebuildCount, 1, "the drop rebuilt no page")
    XCTAssertEqual(resources.selectionLayerBuilds, 1, "and no layer: the move is carried")

    // Lift again at once: still no build, and the layer starts from where the drop left the strokes.
    controller.beginDrag()
    controller.updateDrag(.identity)
    let again = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    assertSame(again, dropped, "lifted again with no move: the same picture", tolerance: 2)
    XCTAssertEqual(resources.selectionLayerBuilds, 1)
    controller.cancelDrag()

    commands.undo()
    let undone = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4, resources: resources)
    assertSame(undone, before, "undo: the exact picture of before")
    XCTAssertEqual(resources.rebuildCount, 1)
  }

  func testAPictureOfARegionIsThePageAsTheScreenDrawsIt() throws {
    let context = try makeContext()
    let store = StrokeStore()
    // All white: in the reference (white ink on black) a pixel's value is then the ink's coverage.
    var rng = SplitMix64(seed: 2)
    let selected = (0..<20).map { _ in curve(store, from: Vec2(rng.uniform(5, 95), rng.uniform(5, 95)), to: Vec2(rng.uniform(5, 95), rng.uniform(5, 95)), grey: 255, radius: rng.uniform(0.8, 2)) }
    store.append(contentsOf: selected, to: page.id)
    let renderer = try NotebookRenderer.inkRenderer(context: context, strokes: store)
    let layout = NotebookLayout(pages: [page])
    let scene = NotebookScene(pages: [page], layout: layout)
    let state = SelectionState()
    renderer.selection = state
    select(state, selected)
    state.lift()
    state.move(to: .translation(Vec2(5000, 0)), target: page.id, offset: .zero)   // a lift in progress must not show in the picture

    let rect = Rect(x: 20, y: 25, width: 60, height: 50)
    let image = try XCTUnwrap(renderer.renderRegion(scene: scene, page: page.id, rect: rect, pixelsPerUnit: 4))
    XCTAssertEqual(image.width, 240)
    XCTAssertEqual(image.height, 200)
    let reference = try RenderHarness.render(context: context, store: store, page: page, pixelsPerUnit: 4)
    // Ink is white on black in the reference: its value is the coverage; on the paper (#2B2B2B) the picture is paper + (white - paper) coverage.
    let paper = 43.0 / 255
    var worst = 0.0
    for y in 0..<image.height {
      for x in 0..<image.width {
        let cover = reference.value(Int(rect.minX) * 4 + x, Int(rect.minY) * 4 + y)
        let expected = paper * (1 - cover) + cover
        let got = Double(image.bytes[(y * image.width + x) * 4 + 2]) / 255
        worst = max(worst, abs(got - expected))
      }
    }
    XCTAssertLessThan(worst, 0.012, "the picture is the paper with the ink on it, through the same renderer (worst \(worst))")
    XCTAssertNil(renderer.renderRegion(scene: scene, page: page.id, rect: Rect(x: 200, y: 200, width: 10, height: 10), pixelsPerUnit: 4), "a region off the page has no picture")
    let cg = try XCTUnwrap(PNGEncoder.cgImage(image), "the preview's picture needs no encoder")
    XCTAssertEqual(cg.width, image.width)
    XCTAssertEqual(cg.height, image.height)
    let png = try XCTUnwrap(PNGEncoder.encode(image))
    XCTAssertEqual(PNGEncoder.size(ofPNG: png)?.width, 240)
    XCTAssertEqual(PNGEncoder.size(ofPNG: png)?.height, 200)
  }

  func testTheOverlayDrawsTheLoopClosedByAStraightLineAndTheSelectedAreaAsItsDashedOutlineWithQuietCornerHandles() throws {
    let layout = NotebookLayout(pages: [page])
    let camera = Camera(centre: Vec2(50, 70), zoom: 2, viewport: Vec2(300, 300))
    let cursor = ToolCursor()
    cursor.showLoop([Vec2(10, 30), Vec2(60, 30), Vec2(60, 80)])
    let loopOnly = OverlayRenderer.primitives(cursor: cursor, selection: nil, layout: layout, camera: camera)
    XCTAssertEqual(loopOnly.filter { $0.kind == 0 && $0.dashOn > 0 }.count, 3, "the loop is closed: three points, three dashed sides, the last one the straight closing line")
    let closing = try XCTUnwrap(loopOnly.filter { $0.kind == 0 && $0.dashOn > 0 }.last)
    let last = camera.viewPoint(fromNotebook: Vec2(60, 80)), first = camera.viewPoint(fromNotebook: Vec2(10, 30))
    XCTAssertEqual(Double(closing.p0.x), last.x, accuracy: 1e-3)
    XCTAssertEqual(Double(closing.p1.y), first.y, accuracy: 1e-3, "it joins the last point back to the first")

    let state = SelectionState()
    let store = StrokeStore()
    let (_, selected) = content(store)
    let triangle = [Vec2(10, 25), Vec2(70, 25), Vec2(40, 70)]
    state.select(Selection(page: page.id, sets: [StrokeSet(page: page.id, strokes: selected)], outline: triangle))
    let list = OverlayRenderer.primitives(cursor: nil, selection: state, layout: layout, camera: camera)
    let discs = list.filter { $0.kind == 1 }
    XCTAssertEqual(discs.count, 4, "four small corner handles on the outline's bounds, no rotate handle")
    XCTAssertEqual(list.filter { $0.kind == 0 && $0.dashOn > 0 }.count, 3, "the outline is the drawn shape, dashed: no box")
    XCTAssertEqual(list.filter { $0.kind == 0 }.count, 6, "each side is a halo line and a dashed line, nothing else")
    XCTAssertLessThanOrEqual(discs[0].radius, 4)
    // Handle size is in view points: the same disc radius at another zoom.
    let far = OverlayRenderer.primitives(cursor: nil, selection: state, layout: layout, camera: Camera(centre: Vec2(50, 70), zoom: 6, viewport: Vec2(300, 300)))
    XCTAssertEqual(far.filter { $0.kind == 1 }.map { $0.radius }, discs.map { $0.radius }, "constant size on the glass at every zoom")
    // The corners follow the page: the area's top-left in the view at zoom 2; the outline's first point is where the page puts it.
    let box = state.selection!.area
    XCTAssertEqual(box, Rect(x: 10, y: 25, width: 60, height: 45))
    let topLeft = camera.viewPoint(fromNotebook: layout.frames[0].rect.origin + Vec2(box.minX, box.minY))
    XCTAssertEqual(Double(discs[0].p0.x), topLeft.x, accuracy: 1e-3)
    XCTAssertEqual(Double(discs[0].p0.y), topLeft.y, accuracy: 1e-3)
    let firstSide = try XCTUnwrap(list.first { $0.kind == 0 })
    let p0 = camera.viewPoint(fromNotebook: layout.frames[0].rect.origin + triangle[0])
    XCTAssertEqual(Double(firstSide.p0.x), p0.x, accuracy: 1e-3)
    // A lifted selection's outline is drawn with its transform: moved 10 right, 5 down.
    state.lift()
    state.move(to: .translation(Vec2(10, 5)), target: page.id, offset: .zero)
    let moved = OverlayRenderer.primitives(cursor: nil, selection: state, layout: layout, camera: camera)
    let movedFirst = try XCTUnwrap(moved.first { $0.kind == 0 })
    XCTAssertEqual(Double(movedFirst.p0.x), camera.viewPoint(fromNotebook: layout.frames[0].rect.origin + triangle[0] + Vec2(10, 5)).x, accuracy: 1e-3)
    XCTAssertEqual(MemoryLayout<OverlayPrimitive>.stride, 80)
    XCTAssertEqual(MemoryLayout<PageUniforms>.stride, 112)
  }
}
