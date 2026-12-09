import XCTest
@testable import InkCore

final class StrokeStoreTests: XCTestCase {
  final class Recorder: StrokeStoreObserver {
    var events: [(PageID, StrokeChange)] = []
    func strokeStore(_ store: StrokeStore, page: PageID, didChange change: StrokeChange) { events.append((page, change)) }
  }

  func stroke(_ store: StrokeStore, x: Double = 10, segments: Int = 3, color: UInt32 = 0xFFFFFF) -> Stroke {
    var points: [StrokeNode] = []
    for k in 0..<(segments + 2) { points.append(StrokeNode(Vec2(x + Double(k) * 5, 20 + Double(k % 2) * 3), radius: 1)) }
    return Stroke(id: store.makeStrokeID(), color: InkColor(hex: color), nodes: StrokeChain.smooth(points))
  }

  func testAppendKeepsOrderOffsetsAndTheIdIndex() {
    let store = StrokeStore()
    let page = PageID()
    let a = stroke(store), b = stroke(store, segments: 5), c = stroke(store, segments: 1)
    store.append(contentsOf: [a, b], to: page)
    store.append(c, to: page)
    let p = store.strokes(on: page)!
    XCTAssertEqual(p.strokes.map { $0.id }, [a.id, b.id, c.id])
    XCTAssertEqual(p.segmentOffsets, [0, 3, 8, 9])
    XCTAssertEqual(p.segmentCount, 9)
    XCTAssertEqual(p.index(of: b.id), 1)
    XCTAssertEqual(p.locate(segment: 0)?.stroke, 0)
    XCTAssertEqual(p.locate(segment: 3)?.stroke, 1)
    XCTAssertEqual(p.locate(segment: 7)?.segment, 4)
    XCTAssertEqual(p.locate(segment: 8)?.stroke, 2)
    XCTAssertNil(p.locate(segment: 9))
    XCTAssertEqual(store.totalStrokeCount, 3)
  }

  func testNothingIsAllocatedForAPageWithoutStrokes() {
    let store = StrokeStore()
    XCTAssertNil(store.strokes(on: PageID()))
    XCTAssertEqual(store.strokeCount(on: PageID()), 0)
  }

  func testIDsAreUniqueAndImportedIDsAreRespected() {
    let store = StrokeStore()
    let first = store.makeStrokeID()
    store.append(Stroke(id: StrokeID(500), color: InkColor(hex: 0), nodes: []), to: PageID())
    XCTAssertGreaterThan(store.makeStrokeID().raw, 500)
    XCTAssertNotEqual(first, store.makeStrokeID())
  }

  func testObserversAreToldPerPageAndOnlyForThatPage() {
    let store = StrokeStore()
    let p1 = PageID(), p2 = PageID()
    let all = Recorder(), only1 = Recorder()
    store.observers.add(all)
    store.addObserver(only1, for: p1)
    store.append(stroke(store), to: p1)
    store.append(stroke(store), to: p2)
    XCTAssertEqual(all.events.count, 2)
    XCTAssertEqual(only1.events.count, 1)
    XCTAssertEqual(only1.events[0].0, p1)
    XCTAssertEqual(only1.events[0].1, .appended(range: 0..<1))
    store.removeObserver(only1, for: p1)
    store.append(stroke(store), to: p1)
    XCTAssertEqual(only1.events.count, 1)
  }

  func testExtendingTheLiveStrokeIsIncrementalAndO1InTheOffsets() {
    let store = StrokeStore()
    let page = PageID()
    let rec = Recorder()
    store.observers.add(rec)
    let live = Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: [StrokeNode(x: 0, y: 0, r: 1)])
    store.append(stroke(store), to: page)
    store.append(live, to: page)
    let p = store.strokes(on: page)!
    let before = p.revision
    // a dot becomes a chain: the dot's one "segment" is replaced
    store.extend(live.id, on: page, with: [StrokeNode(x: 5, y: 1, r: 1), StrokeNode(x: 10, y: 0, r: 1)])
    XCTAssertEqual(p.segmentCount, 3 + 1)
    store.extend(live.id, on: page, with: [StrokeNode(x: 15, y: -1, r: 1)])   // control only: not a segment yet
    XCTAssertEqual(p.segmentCount, 3 + 1)
    store.extend(live.id, on: page, with: [StrokeNode(x: 20, y: 0, r: 1)])
    XCTAssertEqual(p.segmentCount, 3 + 2)
    XCTAssertEqual(p.revision, before + 3)
    XCTAssertEqual(rec.events.last?.1, .extended(index: 1, nodesBefore: 4))
    XCTAssertTrue(rec.events.last!.1.isIncremental)
  }

  func testRemoveReplaceTransformManyAtOnceWithOneNotificationEach() {
    let store = StrokeStore()
    let page = PageID()
    let rec = Recorder()
    store.observers.add(rec)
    let strokes = (0..<50).map { stroke(store, x: Double($0)) }
    store.append(contentsOf: strokes, to: page)
    let p = store.strokes(on: page)!

    store.transform(Set(strokes.prefix(10).map { $0.id }), on: page, by: .translation(100, 0))
    XCTAssertEqual(p.strokes[0].nodes[0].x, strokes[0].nodes[0].x + 100, accuracy: 1e-4)
    XCTAssertEqual(p.strokes[10].nodes[0], strokes[10].nodes[0])
    store.transform([strokes[20].id], on: page, by: .scale(2))
    XCTAssertEqual(p.strokes[20].nodes[0].r, strokes[20].nodes[0].r * 2, accuracy: 1e-5)

    var edited = strokes[30]
    edited.color = InkColor(hex: 0xFF0000)
    store.replace([edited], on: page)
    XCTAssertEqual(p.strokes[30].color, InkColor(hex: 0xFF0000))
    XCTAssertEqual(p.index(of: edited.id), 30, "keeps its place in the order")

    store.remove(Set(strokes.prefix(25).map { $0.id }), from: page)
    XCTAssertEqual(p.count, 25)
    XCTAssertEqual(p.index(of: strokes[25].id), 0)
    XCTAssertEqual(p.segmentCount, 25 * 3)
    XCTAssertEqual(p.segmentOffsets.count, 26)

    XCTAssertEqual(rec.events.map { $0.1 }, [
      .appended(range: 0..<50), .transformed(count: 10), .transformed(count: 1), .replaced(count: 1), .removed(count: 25),
    ])
    store.removeAll(on: page)
    XCTAssertEqual(rec.events.last?.1, .cleared)
    XCTAssertEqual(p.count, 0)
  }

  func testRevisionBumpsOnEveryChangeSoABufferKnowsItIsStale() {
    let store = StrokeStore()
    let page = PageID()
    store.append(stroke(store), to: page)
    let p = store.strokes(on: page)!
    var seen = p.revision
    for step in 0..<3 {
      switch step {
      case 0: store.append(stroke(store), to: page)
      case 1: store.transform(Set(p.strokes.map { $0.id }), on: page, by: .translation(1, 1))
      default: store.remove([p.strokes[0].id], from: page)
      }
      XCTAssertGreaterThan(p.revision, seen)
      seen = p.revision
    }
  }

  func testTheSpatialIndexFollowsAppendsAndIsRebuiltAfterRemovals() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(595, 842)
    let strokes = (0..<40).map { stroke(store, x: Double($0 % 10) * 50, segments: 4) }
    store.append(contentsOf: Array(strokes.prefix(20)), to: page)
    let p = store.strokes(on: page)!
    let all = Rect(x: -10, y: -10, width: 700, height: 900)
    XCTAssertEqual(p.segments(near: all, pageSize: size).count, 20 * 4)
    store.append(contentsOf: Array(strokes.suffix(20)), to: page)   // grid exists: updated in place
    XCTAssertEqual(p.segments(near: all, pageSize: size).count, 40 * 4)
    // A narrow query returns only nearby segments, all of which really are near.
    let window = Rect(x: 0, y: 0, width: 60, height: 60)
    let near = p.segments(near: window, pageSize: size)
    XCTAssertLessThan(near.count, 40 * 4)
    XCTAssertFalse(near.isEmpty)
    for n in near {
      let loc = p.locate(segment: Int(n))!
      let seg = p.strokes[loc.stroke].segment(loc.segment)
      XCTAssertTrue(seg.bounds.intersects(Rect(x: -32, y: -32, width: 124, height: 124)), "within the cell-rounded window")
    }
    store.remove(Set(strokes.prefix(10).map { $0.id }), from: page)
    XCTAssertEqual(p.segments(near: all, pageSize: size).count, 30 * 4)
  }

  // MARK: The live stroke

  func testTheLiveStrokeIsNotInThePageUntilItIsCommitted() {
    let store = StrokeStore()
    let page = PageID()
    let rec = Recorder()
    store.observers.add(rec)
    let id = store.makeStrokeID()
    let nodes = [StrokeNode(x: 0, y: 0, r: 1), StrokeNode(x: 1, y: 0, r: 1), StrokeNode(x: 2, y: 0, r: 1)]
    store.setLive(page: page, id: id, color: InkColor(hex: 0xFFFFFF), nodes: nodes)
    XCTAssertEqual(store.live?.nodes, nodes)
    XCTAssertEqual(store.strokeCount(on: page), 0, "not in the page's list")
    XCTAssertEqual(rec.events.last?.1, .live)
    let first = store.live!.revision
    store.setLive(page: page, id: id, color: InkColor(hex: 0xFFFFFF), nodes: nodes + [StrokeNode(x: 3, y: 0, r: 1), StrokeNode(x: 4, y: 0, r: 1)])
    XCTAssertGreaterThan(store.live!.revision, first)
    XCTAssertEqual(store.strokeCount(on: page), 0)

    let stroke = Stroke(id: id, color: InkColor(hex: 0xFFFFFF), nodes: store.live!.nodes)
    let range = store.commitLive(stroke, to: page)
    XCTAssertEqual(range, 0..<1)
    XCTAssertNil(store.live)
    XCTAssertEqual(store.strokes(on: page)?.strokes, [stroke])
    let kinds = rec.events.suffix(2).map { $0.1 }
    XCTAssertEqual(kinds, [.live, .appended(range: 0..<1)], "cleared first, then appended")
  }

  func testClearingTheLiveStrokeAndClearingTheStore() {
    let store = StrokeStore()
    let page = PageID()
    store.setLive(page: page, id: store.makeStrokeID(), color: InkColor(hex: 0), nodes: [StrokeNode(x: 0, y: 0, r: 1)])
    store.clearLive()
    XCTAssertNil(store.live)
    store.clearLive()   // harmless twice
    store.setLive(page: page, id: store.makeStrokeID(), color: InkColor(hex: 0), nodes: [StrokeNode(x: 0, y: 0, r: 1)])
    store.removeAll()
    XCTAssertNil(store.live)
  }
}
