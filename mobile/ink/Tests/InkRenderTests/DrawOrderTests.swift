import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// The page's draw list is built once and then patched in place by every edit (ink step 4 follow-up): after any mix of edits it
/// is exactly the list a fresh build from the runs makes, it is never rebuilt, and the elements an edit writes or removes are
/// the instances of the strokes it touched, not those of the page.
final class DrawOrderTests: XCTestCase {
  let pageSize = Vec2(300, 300)

  func device() throws -> MTLDevice {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
    return device
  }

  func curve(_ store: StrokeStore, _ rng: inout SplitMix64) -> Stroke {
    var points: [StrokeNode] = []
    let a = Vec2(rng.uniform(10, 290), rng.uniform(10, 290))
    let b = Vec2(rng.uniform(10, 290), rng.uniform(10, 290))
    for k in 0...Int(rng.uniform(3, 9)) {
      let t = Double(k) / 6
      points.append(StrokeNode(x: Float(a.x + (b.x - a.x) * t), y: Float(a.y + (b.y - a.y) * t + 5 * sin(t * 6)), r: 1.5))
    }
    return Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.smooth(points))
  }

  /// What a fresh build of the list makes: the runs, flattened, in z-order.
  func expectedOrder(_ buffers: PageStrokeBuffers, hiddenPositions: Set<Int> = []) -> [UInt32] {
    var out: [UInt32] = []
    for (i, run) in buffers.runsForTesting.enumerated() where !hiddenPositions.contains(i) { for k in 0..<run.count { out.append(run.start + k) } }
    return out
  }

  func touchedInstances(_ edit: StrokeEdit) -> Int {
    edit.changes.reduce(0) { $0 + $1.removed.reduce(0) { $0 + $1.segmentCount } + $1.inserted.reduce(0) { $0 + $1.segmentCount } }
  }

  func testEditsPatchTheListInPlaceAndNeverRebuildIt() throws {
    let device = try device()
    let store = StrokeStore()
    let id = PageID()
    var rng = SplitMix64(seed: 11)
    var strokes = (0..<600).map { _ in curve(store, &rng) }
    store.append(contentsOf: strokes, to: id)
    let page = try XCTUnwrap(store.strokes(on: id))
    let buffers = PageStrokeBuffers(device: device)
    _ = buffers.drawPlan(for: page, pageSize: pageSize, visible: Rect(origin: .zero, size: pageSize))
    XCTAssertTrue(buffers.isPristine)
    XCTAssertEqual(buffers.orderBuilds, 0, "a page nobody edited draws every instance in order: no list")

    var lastSplice: StrokeEdit?
    for round in 0..<80 {
      let patchedBefore = buffers.orderElementsPatched
      let buildsBefore = buffers.orderBuilds
      var edit: StrokeEdit?
      switch round % 5 {
      case 0:   // a few strokes cut in two (the in-place path)
        let picks = (0..<3).map { _ in strokes[Int(rng.uniform(0, Double(strokes.count)))] }
        edit = store.splice(picks.map { s in
          let mid = (s.nodes.count / 2) & ~1
          return StrokeSplice(id: s.id, fragments: [
            Stroke(id: store.makeStrokeID(), color: s.color, nodes: Array(s.nodes[0...max(mid, 0)])),
            Stroke(id: store.makeStrokeID(), color: s.color, nodes: Array(s.nodes[max(mid, 0)...])),
          ])
        }, on: id)
        lastSplice = edit
      case 1:   // the undo of that splice
        if let last = lastSplice, store.apply(last.inverse, on: id) { edit = last.inverse }
      case 2:   // twelve removed at once (the merging path)
        let picks = Set((0..<12).map { _ in strokes[Int(rng.uniform(0, Double(strokes.count)))].id })
        edit = store.remove(picks, from: id)
      case 3:   // an append on an edited page
        store.append(curve(store, &rng), to: id)
      default:  // an insert in the middle
        edit = store.insert([curve(store, &rng), curve(store, &rng)], at: Int(rng.uniform(0, Double(page.count))), on: id)
      }
      strokes = page.strokes
      _ = buffers.drawPlan(for: page, pageSize: pageSize, visible: Rect(origin: .zero, size: pageSize))
      guard !buffers.isPristine else { continue }
      XCTAssertEqual(buffers.order, expectedOrder(buffers), "round \(round): the patched list is the list a fresh build makes")
      var at = 0
      for (i, run) in buffers.runsForTesting.enumerated() {
        XCTAssertEqual(buffers.orderStart[i], at, "round \(round): run \(i) starts where the runs before it end")
        at += Int(run.count)
      }
      XCTAssertEqual(at, buffers.order.count)
      if let edit, buffers.orderBuilds == buildsBefore {
        XCTAssertEqual(buffers.orderElementsPatched - patchedBefore, touchedInstances(edit), "round \(round): an edit writes the instances of the strokes it touched, not the page's")
      }
    }
    XCTAssertEqual(buffers.orderBuilds, 1, "80 edits of every kind: the list was built once")
  }

  func testHiddenStrokesAreLeftOutOfTheListAndComeBack() throws {
    let device = try device()
    let store = StrokeStore()
    let id = PageID()
    var rng = SplitMix64(seed: 5)
    let strokes = (0..<50).map { _ in curve(store, &rng) }
    store.append(contentsOf: strokes, to: id)
    let page = try XCTUnwrap(store.strokes(on: id))
    let buffers = PageStrokeBuffers(device: device)
    let visible = Rect(origin: .zero, size: pageSize)
    let all = buffers.drawPlan(for: page, pageSize: pageSize, visible: visible)
    XCTAssertFalse(all.listed)
    let total = all.count

    let hidden = Set([strokes[3].id, strokes[4].id, strokes[40].id])
    buffers.setHidden(hidden)
    let plan = buffers.drawPlan(for: page, pageSize: pageSize, visible: visible)
    XCTAssertTrue(plan.listed, "a pristine page with hidden strokes draws through a list")
    XCTAssertEqual(plan.count, total - hidden.reduce(0) { $0 + (page.stroke($1)?.segmentCount ?? 0) })
    XCTAssertEqual(buffers.order, expectedOrder(buffers, hiddenPositions: [3, 4, 40]))

    // An edit while strokes are hidden (the drop of a selection is one) rebuilds the list from the runs, hidden ones still out.
    let removed = store.remove([strokes[10].id], from: id)
    XCTAssertNotNil(removed)
    _ = buffers.drawPlan(for: page, pageSize: pageSize, visible: visible)
    XCTAssertEqual(buffers.order, expectedOrder(buffers, hiddenPositions: Set(hidden.compactMap { page.index(of: $0) })))

    buffers.setHidden([])
    let back = buffers.drawPlan(for: page, pageSize: pageSize, visible: visible)
    XCTAssertEqual(back.count, buffers.liveInstanceCount, "nothing hidden: every live instance is drawn again")
    XCTAssertEqual(buffers.order, expectedOrder(buffers))
  }
}
