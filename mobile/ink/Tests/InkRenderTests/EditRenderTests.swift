import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// Edits (a stroke cut into pieces, strokes erased, an undo) take the GPU buffers by replaying the page's edit journal: what
/// is on the screen afterwards must be what a fresh build of the same page draws, the z-order of overlapping strokes must
/// survive, dead instances must draw nothing, and no edit may rebuild the page.
final class EditRenderTests: XCTestCase {
  let pageSize = Vec2(100, 100)
  var page: Page { Page(size: pageSize, paper: PaperTemplate.blank.makePaper()) }

  func makeContext() throws -> MetalContext {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    return try MetalContext()
  }

  func node(_ x: Double, _ y: Double, _ r: Double) -> StrokeNode { StrokeNode(Vec2(x, y), radius: r) }

  /// A stroke along a gentle curve from (x0, y0) to (x1, y1) in grey `grey`.
  func curve(_ store: StrokeStore, from a: Vec2, to b: Vec2, grey: UInt32, radius: Double = 2.2, bend: Double = 6) -> Stroke {
    var points: [StrokeNode] = []
    for k in 0...6 {
      let t = Double(k) / 6
      points.append(node(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t + bend * sin(t * .pi), radius))
    }
    let g = grey & 0xFF
    return Stroke(id: store.makeStrokeID(), color: InkColor(hex: g << 16 | g << 8 | g), nodes: StrokeChain.smooth(points))
  }

  /// The stroke cut at its middle node into two pieces that together are exactly its segments.
  func halves(of s: Stroke, store: StrokeStore) -> [Stroke] {
    let mid = (s.nodes.count / 2) & ~1   // an end node
    let first = Array(s.nodes[0...mid])
    let second = Array(s.nodes[mid...])
    return [Stroke(id: store.makeStrokeID(), color: s.color, nodes: first), Stroke(id: store.makeStrokeID(), color: s.color, nodes: second)]
  }

  func noise(_ store: StrokeStore, count: Int, seed: UInt64) -> [Stroke] {
    var rng = SplitMix64(seed: seed)
    return (0..<count).map { i in
      curve(store, from: Vec2(rng.uniform(5, 95), rng.uniform(5, 95)), to: Vec2(rng.uniform(5, 95), rng.uniform(5, 95)), grey: UInt32(90 + (i * 37) % 160), radius: rng.uniform(0.8, 2.4), bend: rng.uniform(-8, 8))
    }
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

  // MARK: Edits equal a fresh build

  func testAnEditedPageDrawsExactlyWhatAFreshBuildOfItDraws() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let p = page
    let strokes = noise(store, count: 60, seed: 4)
    store.append(contentsOf: strokes, to: p.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    let before = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    XCTAssertEqual(resources.rebuildCount, 1)

    var splices: [StrokeSplice] = []
    for i in [5, 6, 20, 41, 42, 43, 57] { splices.append(StrokeSplice(id: strokes[i].id, fragments: halves(of: strokes[i], store: store))) }
    splices.append(StrokeSplice(id: strokes[10].id, fragments: []))   // one erased whole
    let edit = try XCTUnwrap(store.splice(splices, on: p.id))
    let edited = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    let fresh = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4)
    assertSame(edited, fresh, "the mirrored page and a page built from scratch")
    XCTAssertEqual(resources.rebuildCount, 1, "the edit rebuilt nothing")
    XCTAssertEqual(resources.editsAppliedCount, 1)
    XCTAssertGreaterThan(resources.statistics.deadInstances, 0)

    // Undo: the original strokes, in their places: byte for byte the first picture.
    store.apply(edit.inverse, on: p.id)
    let undone = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    assertSame(undone, before, "undo restores the picture exactly")
    XCTAssertEqual(resources.rebuildCount, 1)
    // Redo.
    store.apply(edit, on: p.id)
    let redone = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    assertSame(redone, edited, "redo gives the edited picture again")
    XCTAssertEqual(resources.rebuildCount, 1)
  }

  func testManyEditsInARowStayEqualToAFreshBuild() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let p = page
    var strokes = noise(store, count: 80, seed: 9)
    store.append(contentsOf: strokes, to: p.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    _ = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 3, resources: resources)
    var rng = SplitMix64(seed: 3)
    for round in 0..<12 {
      var splices: [StrokeSplice] = []
      for _ in 0..<(1 + round % 4) {
        let s = strokes[Int(rng.uniform(0, Double(strokes.count)))]
        splices.append(StrokeSplice(id: s.id, fragments: round % 3 == 0 ? [] : halves(of: s, store: store)))
      }
      if let edit = store.splice(splices, on: p.id) {
        let removed = Set(edit.removedIDs)
        strokes.removeAll { removed.contains($0.id) }
        strokes += edit.changes.flatMap { $0.inserted }
      }
      if round % 5 == 4 { store.append(curve(store, from: Vec2(10, 10), to: Vec2(90, 80), grey: 255), to: p.id) }   // an append between edits
      let live = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 3, resources: resources)
      let fresh = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 3)
      assertSame(live, fresh, "round \(round)")
    }
    XCTAssertEqual(resources.rebuildCount, 1, "twelve edits and two appends, one build")
  }

  // MARK: z-order and dead instances

  func testAPieceStaysUnderTheStrokesThatWereOnTopOfIt() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let p = page
    // A white stroke along y = 50 under a grey stroke along x = 50: where they cross the grey is on top.
    let under = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(10, 50, 3), to: node(90, 50, 3)))
    let over = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x606060), nodes: StrokeChain.line(from: node(50, 10, 3), to: node(50, 90, 3)))
    store.append(contentsOf: [under, over], to: p.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    let before = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    let cross = (x: 50 * 4, y: 50 * 4)
    XCTAssertEqual(before.value(cross.x, cross.y), 0x60 / 255.0, accuracy: 0.02, "the grey stroke is on top")

    // The white stroke is cut in two through the crossing; its pieces are new instances at the end of the buffer.
    let pieces = [
      Stroke(id: store.makeStrokeID(), color: under.color, nodes: StrokeChain.line(from: node(10, 50, 3), to: node(46, 50, 3))),
      Stroke(id: store.makeStrokeID(), color: under.color, nodes: StrokeChain.line(from: node(46, 50, 3), to: node(90, 50, 3))),
    ]
    store.splice([StrokeSplice(id: under.id, fragments: pieces)], on: p.id)
    let after = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    XCTAssertEqual(after.value(cross.x, cross.y), 0x60 / 255.0, accuracy: 0.02, "the second piece covers the crossing yet is still under the grey stroke")
    XCTAssertEqual(after.value(20 * 4, 50 * 4), 1, accuracy: 0.02, "and is drawn elsewhere")
    XCTAssertEqual(resources.rebuildCount, 1)
  }

  func testRemovedStrokesLeaveNothingAndANewStrokeLandsOnTop() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let p = page
    let a = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(10, 30, 3), to: node(90, 30, 3)))
    let b = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(10, 70, 3), to: node(90, 70, 3)))
    store.append(contentsOf: [a, b], to: p.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    _ = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    store.remove([a.id], from: p.id)
    let gone = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    XCTAssertEqual(gone.value(50 * 4, 30 * 4), 0, accuracy: 0.01, "a dead instance draws nothing")
    XCTAssertEqual(gone.value(50 * 4, 70 * 4), 1, accuracy: 0.02)
    // A stroke drawn after the edits goes on top of everything (an append on an edited page).
    let top = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x808080), nodes: StrokeChain.line(from: node(50, 60, 4), to: node(50, 80, 4)))
    store.append(top, to: p.id)
    let drawn = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 4, resources: resources)
    XCTAssertEqual(drawn.value(50 * 4, 70 * 4), 0x80 / 255.0, accuracy: 0.02)
    XCTAssertEqual(resources.rebuildCount, 1)
  }

  func testEmptyingAPageAndFillingItAgainDrawsTheNewStrokes() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let p = page
    let a = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(10, 30, 3), to: node(90, 30, 3)))
    store.append(a, to: p.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    _ = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 2, resources: resources)
    let edit = try XCTUnwrap(store.remove([a.id], from: p.id))
    let empty = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 2, resources: resources)
    XCTAssertEqual(empty.value(50 * 2, 30 * 2), 0, accuracy: 0.01)
    store.apply(edit.inverse, on: p.id)
    let back = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 2, resources: resources)
    XCTAssertEqual(back.value(50 * 2, 30 * 2), 1, accuracy: 0.02)
  }

  // MARK: Compaction

  func testCompactionFreesDeadInstancesWithoutChangingAPixel() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let p = page
    let strokes = noise(store, count: 300, seed: 21)
    store.append(contentsOf: strokes, to: p.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    _ = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 2, resources: resources)
    XCTAssertFalse(resources.compactOnePage(), "nothing is dead yet")
    // Cut every stroke in two, then the pieces again: more than a quarter of the instances are dead.
    var current = strokes
    for _ in 0..<3 {
      var next: [Stroke] = []
      var splices: [StrokeSplice] = []
      for s in current {
        let parts = halves(of: s, store: store)
        splices.append(StrokeSplice(id: s.id, fragments: parts))
        next += parts
      }
      store.splice(splices, on: p.id)
      current = next
    }
    let dirty = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 2, resources: resources)
    XCTAssertGreaterThan(resources.statistics.deadInstances, 2048)
    XCTAssertEqual(resources.rebuildCount, 1)
    XCTAssertTrue(resources.compactOnePage())
    XCTAssertEqual(resources.compactionCount, 1)
    let compact = try RenderHarness.render(context: context, store: store, page: p, pixelsPerUnit: 2, resources: resources)
    assertSame(compact, dirty, "compaction changes no pixel")
    XCTAssertEqual(resources.statistics.deadInstances, 0)
    XCTAssertFalse(resources.compactOnePage())
  }

  // MARK: The window of cells in view

  func testTheWindowListFollowsEditsAndKeepsZOrder() throws {
    let context = try makeContext()
    let store = StrokeStore()
    let big = Page(size: Vec2(224, 224), paper: PaperTemplate.blank.makePaper())
    // A white bar and a grey bar crossing in the top-left corner cells; strokes elsewhere.
    let under = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: node(10, 40, 3), to: node(80, 40, 3)))
    let over = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0x606060), nodes: StrokeChain.line(from: node(45, 10, 3), to: node(45, 80, 3)))
    store.append(contentsOf: [under, over] + noise(store, count: 40, seed: 2).map { s in
      var moved = s
      moved.nodes = s.nodes.map { StrokeNode(x: $0.x + 120, y: $0.y + 120, r: $0.r) }
      return moved
    }, to: big.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    let view = Rect(x: 0, y: 0, width: 90, height: 90)   // 3 x 3 of 7 x 7 cells: a window list, not everything
    _ = try RenderHarness.render(context: context, store: store, page: big, pixelsPerUnit: 2, resources: resources, visible: view)
    let pieces = [
      Stroke(id: store.makeStrokeID(), color: under.color, nodes: StrokeChain.line(from: node(10, 40, 3), to: node(42, 40, 3))),
      Stroke(id: store.makeStrokeID(), color: under.color, nodes: StrokeChain.line(from: node(42, 40, 3), to: node(80, 40, 3))),
    ]
    store.splice([StrokeSplice(id: under.id, fragments: pieces)], on: big.id)
    let windowed = try RenderHarness.render(context: context, store: store, page: big, pixelsPerUnit: 2, resources: resources, visible: view)
    let whole = try RenderHarness.render(context: context, store: store, page: big, pixelsPerUnit: 2)
    XCTAssertLessThan(resources.statistics.instancesDrawn, resources.statistics.segments, "the window drew fewer instances than the page has")
    var differing = 0
    for y in 0..<(90 * 2) {
      for x in 0..<(90 * 2) where abs(windowed.value(x, y) - whole.value(x, y)) > 0.004 { differing += 1 }
    }
    XCTAssertEqual(differing, 0, "the windowed picture equals the whole one inside the window")
    XCTAssertEqual(windowed.value(45 * 2, 40 * 2), 0x60 / 255.0, accuracy: 0.02, "the grey bar is still on top of the cut white one")
    XCTAssertEqual(resources.rebuildCount, 1)
  }
}
