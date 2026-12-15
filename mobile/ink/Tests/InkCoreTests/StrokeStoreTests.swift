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

  func testAppendKeepsOrderTheSegmentCountAndTheIdIndex() {
    let store = StrokeStore()
    let page = PageID()
    let a = stroke(store), b = stroke(store, segments: 5), c = stroke(store, segments: 1)
    store.append(contentsOf: [a, b], to: page)
    store.append(c, to: page)
    let p = store.strokes(on: page)!
    XCTAssertEqual(p.strokes.map { $0.id }, [a.id, b.id, c.id])
    XCTAssertEqual(p.segmentCount, 9)
    XCTAssertEqual(p.index(of: b.id), 1)
    XCTAssertEqual(p.index(of: c.id), 2)
    XCTAssertNil(p.index(of: StrokeID(9999)))
    XCTAssertEqual(p.stroke(b.id), b)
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

  func testTheSpatialIndexIsKeyedByStrokeAndFollowsEveryEdit() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(595, 842)
    let strokes = (0..<40).map { stroke(store, x: Double($0 % 10) * 50, segments: 4) }
    store.append(contentsOf: Array(strokes.prefix(20)), to: page)
    let p = store.strokes(on: page)!
    let all = Rect(x: -10, y: -10, width: 700, height: 900)
    XCTAssertEqual(p.strokeIDs(near: all, pageSize: size).count, 20)
    XCTAssertEqual(p.gridBuilds, 1)
    store.append(contentsOf: Array(strokes.suffix(20)), to: page)   // grid exists: updated in place
    XCTAssertEqual(p.strokeIDs(near: all, pageSize: size).count, 40)
    // A narrow query returns only nearby strokes, all of which really are near.
    let window = Rect(x: 0, y: 0, width: 60, height: 60)
    let near = p.strokeIDs(near: window, pageSize: size)
    XCTAssertLessThan(near.count, 40)
    XCTAssertFalse(near.isEmpty)
    for id in near {
      XCTAssertTrue(p.stroke(id)!.bounds!.intersects(Rect(x: -32, y: -32, width: 124, height: 124)), "within the cell-rounded window")
    }
    store.remove(Set(strokes.prefix(10).map { $0.id }), from: page)
    XCTAssertEqual(p.strokeIDs(near: all, pageSize: size).count, 30)
    XCTAssertEqual(p.gridBuilds, 1, "no edit rebuilt the grid")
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

  // MARK: F3: splice, insert at an index, inverse records

  /// A short horizontal stroke at row `y`, one segment, distinct x so every stroke is its own thing.
  func bar(_ store: StrokeStore, y: Double, color: UInt32 = 0xFFFFFF) -> Stroke {
    Stroke(id: store.makeStrokeID(), color: InkColor(hex: color), nodes: [StrokeNode(x: 10, y: Float(y), r: 1), StrokeNode(x: 20, y: Float(y), r: 1), StrokeNode(x: 30, y: Float(y), r: 1)])
  }

  func fragments(of original: Stroke, store: StrokeStore, count: Int) -> [Stroke] {
    (0..<count).map { k in
      Stroke(id: store.makeStrokeID(), color: original.color, nodes: [StrokeNode(x: 10 + Float(k) * 4, y: original.nodes[0].y, r: 1), StrokeNode(x: 12 + Float(k) * 4, y: original.nodes[0].y, r: 1), StrokeNode(x: 13 + Float(k) * 4, y: original.nodes[0].y, r: 1)])
    }
  }

  func testSpliceReplacesAStrokeByItsPiecesInItsPlaceAndTheInverseRestoresEverything() {
    let store = StrokeStore()
    let page = PageID()
    let rec = Recorder()
    store.observers.add(rec)
    let originals = (0..<8).map { bar(store, y: Double($0) * 10) }
    store.append(contentsOf: originals, to: page)
    let p = store.strokes(on: page)!
    let before = p.strokes
    let pieces = fragments(of: originals[3], store: store, count: 3)
    let edit = store.splice([StrokeSplice(id: originals[3].id, fragments: pieces)], on: page)!
    XCTAssertEqual(p.strokes.map { $0.id }, (originals[0..<3] + pieces + originals[4...]).map { $0.id }, "the pieces take the stroke's place in the z-order")
    XCTAssertEqual(rec.events.last?.1, .spliced(removed: 1, inserted: 3))
    XCTAssertEqual(p.segmentCount, 7 * 1 + 3 * 1)
    XCTAssertNil(p.index(of: originals[3].id))
    XCTAssertEqual(p.index(of: pieces[2].id), 5)

    XCTAssertTrue(store.apply(edit.inverse, on: page))
    XCTAssertEqual(p.strokes, before, "the exact strokes, ids and order are back")
    XCTAssertEqual(p.index(of: originals[3].id), 3)
    XCTAssertNil(p.index(of: pieces[0].id))
    XCTAssertTrue(store.apply(edit, on: page), "redo")
    XCTAssertEqual(p.strokes.map { $0.id }, (originals[0..<3] + pieces + originals[4...]).map { $0.id })
    XCTAssertEqual(edit.inverse.inverse, edit)
  }

  func testASpliceWithNoFragmentsRemovesTheStrokeAndUnknownIDsAreSkipped() {
    let store = StrokeStore()
    let page = PageID()
    let a = bar(store, y: 0), b = bar(store, y: 10)
    store.append(contentsOf: [a, b], to: page)
    let edit = store.splice([StrokeSplice(id: a.id, fragments: []), StrokeSplice(id: StrokeID(777), fragments: [])], on: page)
    XCTAssertEqual(store.strokes(on: page)!.strokes, [b])
    XCTAssertEqual(edit?.removedCount, 1)
    XCTAssertNil(store.splice([StrokeSplice(id: StrokeID(777), fragments: [])], on: page), "nothing to do: no edit, no notification")
  }

  func testInsertAtAnIndexKeepsTheZOrderAndInverts() {
    let store = StrokeStore()
    let page = PageID()
    let strokes = (0..<5).map { bar(store, y: Double($0) * 10) }
    store.append(contentsOf: strokes, to: page)
    let p = store.strokes(on: page)!
    let extra = [bar(store, y: 100), bar(store, y: 110)]
    let edit = store.insert(extra, at: 2, on: page)!
    XCTAssertEqual(p.strokes.map { $0.id }, [strokes[0], strokes[1], extra[0], extra[1], strokes[2], strokes[3], strokes[4]].map { $0.id })
    XCTAssertEqual(p.index(of: extra[1].id), 3)
    XCTAssertEqual(p.index(of: strokes[4].id), 6)
    store.apply(edit.inverse, on: page)
    XCTAssertEqual(p.strokes, strokes)
    store.insert([extra[0]], at: 99, on: page)
    XCTAssertEqual(p.strokes.last, extra[0], "an index past the end appends")
    store.insert([extra[1]], at: -4, on: page)
    XCTAssertEqual(p.strokes.first, extra[1], "and one before the start goes first")
  }

  /// The same edits done the slow, obvious way (arrays), for comparison.
  func testManyChangesAtOnceMatchTheObviousResultOnBothApplyPaths() {
    for splices in [3, 40] {   // under and over the in-place limit
      let store = StrokeStore()
      let page = PageID()
      let strokes = (0..<200).map { bar(store, y: Double($0)) }
      store.append(contentsOf: strokes, to: page)
      let p = store.strokes(on: page)!
      var expected = strokes
      var requests: [StrokeSplice] = []
      var rng = SplitMix64(seed: 5)
      var chosen = Set<Int>()
      while chosen.count < splices { chosen.insert(Int(rng.uniform(0, 200))) }
      var replacements: [Int: [Stroke]] = [:]
      for i in chosen {
        let n = Int(rng.uniform(0, 4))   // 0 removes
        let pieces = fragments(of: strokes[i], store: store, count: n)
        replacements[i] = pieces
        requests.append(StrokeSplice(id: strokes[i].id, fragments: pieces))
      }
      var out: [Stroke] = []
      for (i, s) in expected.enumerated() { if let r = replacements[i] { out += r } else { out.append(s) } }
      expected = out
      let edit = store.splice(requests, on: page)!
      XCTAssertEqual(p.strokes, expected, "\(splices) splices")
      for (i, s) in expected.enumerated() { XCTAssertEqual(p.index(of: s.id), i) }
      XCTAssertEqual(p.segmentCount, expected.reduce(0) { $0 + $1.segmentCount })
      store.apply(edit.inverse, on: page)
      XCTAssertEqual(p.strokes, strokes, "and one undo restores the lot")
      for (i, s) in strokes.enumerated() { XCTAssertEqual(p.index(of: s.id), i) }
    }
  }

  func testAStaleEditDoesNotApply() {
    let store = StrokeStore()
    let page = PageID()
    let a = bar(store, y: 0), b = bar(store, y: 10)
    store.append(contentsOf: [a, b], to: page)
    let edit = store.splice([StrokeSplice(id: a.id, fragments: fragments(of: a, store: store, count: 2))], on: page)!
    store.remove([edit.insertedIDs[0]], from: page)   // the page moved on
    let p = store.strokes(on: page)!
    let state = p.strokes
    XCTAssertFalse(store.apply(edit.inverse, on: page), "the strokes it would remove are not all there")
    XCTAssertEqual(p.strokes, state, "nothing changed")
  }

  func testNestedCutsInOnePlaceKeepTheOrderEvenWhenTheKeyGapRunsOut() {
    let store = StrokeStore()
    let page = PageID()
    let a = bar(store, y: 0), z = bar(store, y: 50)
    store.append(contentsOf: [a, z], to: page)
    let p = store.strokes(on: page)!
    var middle = bar(store, y: 25)
    store.insert([middle], at: 1, on: page)
    // Cut the stroke into three again and again, always the middle piece: the gap between a and z's keys halves each time.
    for _ in 0..<40 {
      let pieces = fragments(of: middle, store: store, count: 3)
      store.splice([StrokeSplice(id: middle.id, fragments: pieces)], on: page)
      middle = pieces[1]
      XCTAssertEqual(p.strokes.first?.id, a.id)
      XCTAssertEqual(p.strokes.last?.id, z.id)
      XCTAssertEqual(p.index(of: middle.id), p.strokes.firstIndex { $0.id == middle.id })
    }
    XCTAssertEqual(p.count, 2 + 1 + 40 * 2)
    for (i, s) in p.strokes.enumerated() { XCTAssertEqual(p.index(of: s.id), i, "every stroke is still found at its place") }
  }

  func testAnEditDoesNotRebuildTheGridAndTheGridStaysExact() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(595, 842)
    let strokes = (0..<300).map { stroke(store, x: Double($0 % 25) * 22, segments: 3) }
    store.append(contentsOf: strokes, to: page)
    let p = store.strokes(on: page)!
    _ = p.strokeIDs(near: Rect(x: 0, y: 0, width: 10, height: 10), pageSize: size)
    XCTAssertEqual(p.gridBuilds, 1)
    var rng = SplitMix64(seed: 11)
    var live = strokes
    for _ in 0..<30 {
      let victim = live.remove(at: Int(rng.uniform(0, Double(live.count))))
      let pieces = fragments(of: victim, store: store, count: Int(rng.uniform(0, 3)))
      let at = p.index(of: victim.id)!
      store.splice([StrokeSplice(id: victim.id, fragments: pieces)], on: page)
      live.insert(contentsOf: pieces, at: at)
    }
    XCTAssertEqual(p.gridBuilds, 1, "splices updated the grid stroke by stroke")
    // Against brute force: every stroke whose bounds touch a probe window is in the grid's answer for it.
    for _ in 0..<40 {
      let q = Rect(x: rng.uniform(0, 500), y: rng.uniform(0, 750), width: rng.uniform(5, 120), height: rng.uniform(5, 120))
      let found = Set(p.strokeIDs(near: q, pageSize: size))
      for s in p.strokes where s.bounds!.intersects(q) { XCTAssertTrue(found.contains(s.id), "stroke \(s.id.raw) overlaps the probe") }
      for id in found { XCTAssertNotNil(p.stroke(id), "the grid holds no stroke that was removed") }
    }
  }

  func testTheJournalCarriesEveryEditInOrderAndAClearRestartsIt() {
    let store = StrokeStore()
    let page = PageID()
    let a = bar(store, y: 0), b = bar(store, y: 10)
    store.append(contentsOf: [a, b], to: page)
    let p = store.strokes(on: page)!
    let start = p.journalEnd
    let epoch = p.epoch
    let e1 = store.splice([StrokeSplice(id: a.id, fragments: fragments(of: a, store: store, count: 2))], on: page)!
    let e2 = store.remove([b.id], from: page)!
    XCTAssertEqual(Array(p.edits(since: start)!), [e1, e2])
    XCTAssertEqual(p.edits(since: p.journalEnd)?.count, 0)
    for _ in 0..<(PageStrokes.journalLimit + 10) { store.append(bar(store, y: 5), to: page) }
    XCTAssertNil(p.edits(since: start), "an old mirror is told to start again")
    store.removeAll(on: page)
    XCTAssertGreaterThan(p.epoch, epoch)
  }

  /// Property test: 10 000 random edits of every kind (append, splice into pieces or nothing, insert at an index, remove,
  /// replace, transform, and undo or redo of an earlier edit when it still fits) against a plain array. After each edit the
  /// list, the z-order lookup, the segment count and a mirror replaying the journal agree with the array; every 250 edits the
  /// grid is checked against a brute-force search and against a grid built from scratch.
  func testTheGridCanBeBuiltAheadOfTheFirstQueryAndOnlyOnce() {
    let store = StrokeStore()
    let page = PageID()
    store.append(contentsOf: (0..<20).map { stroke(store, x: Double($0) * 7) }, to: page)
    let p = store.strokes(on: page)!
    XCTAssertFalse(p.hasGrid)
    XCTAssertTrue(p.prepareGrid(pageSize: Vec2(400, 400)))
    XCTAssertFalse(p.prepareGrid(pageSize: Vec2(400, 400)), "already built")
    _ = p.strokeIDs(near: Rect(x: 0, y: 0, width: 50, height: 50), pageSize: Vec2(400, 400))
    XCTAssertEqual(p.gridBuilds, 1, "the first query found it built")
  }

  func testTenThousandRandomEditsKeepEveryIndexConsistent() {
    let store = StrokeStore()
    let page = PageID()
    let size = Vec2(400, 400)
    var rng = SplitMix64(seed: 2024)
    var model: [Stroke] = []
    var history: [StrokeEdit] = []
    var mirror: [StrokeID] = []
    var mirrorSequence = 0
    func make(_ x: Double, _ y: Double) -> Stroke {
      var points: [StrokeNode] = []
      let n = 2 + Int(rng.uniform(0, 5))
      for k in 0..<n { points.append(StrokeNode(Vec2(x + Double(k) * rng.uniform(1, 9), y + rng.uniform(-6, 6)), radius: rng.uniform(0.3, 2))) }
      return Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: n == 2 ? [points[0]] : StrokeChain.smooth(points))
    }
    func randomStroke() -> Stroke { make(rng.uniform(0, 380), rng.uniform(0, 390)) }
    func apply(_ edit: StrokeEdit, to list: inout [Stroke]) {
      for c in edit.changes.reversed() { list.replaceSubrange(c.index..<(c.index + c.removed.count), with: c.inserted) }
    }
    for step in 0..<10_000 {
      let p = store.strokes(on: page)
      let roll = rng.uniform(0, 1)
      var edit: StrokeEdit?
      if model.isEmpty || roll < 0.2 {
        let new = (0..<(1 + Int(rng.uniform(0, 3)))).map { _ in randomStroke() }
        let before = model.count
        store.append(contentsOf: new, to: page)
        edit = StrokeEdit(changes: [.init(index: before, removed: [], inserted: new)])
      } else if roll < 0.5 {
        var splices: [StrokeSplice] = []
        for _ in 0..<(1 + Int(rng.uniform(0, 4))) {
          let victim = model[Int(rng.uniform(0, Double(model.count)))]
          let pieces = (0..<Int(rng.uniform(0, 3.99))).map { _ in make(Double(victim.nodes[0].x), Double(victim.nodes[0].y)) }
          splices.append(StrokeSplice(id: victim.id, fragments: pieces))
        }
        edit = store.splice(splices, on: page)
      } else if roll < 0.6 {
        edit = store.insert([randomStroke()], at: Int(rng.uniform(0, Double(model.count + 1))), on: page)
      } else if roll < 0.68 {
        edit = store.remove(Set((0..<3).map { _ in model[Int(rng.uniform(0, Double(model.count)))].id }), from: page)
      } else if roll < 0.74 {
        var moved = model[Int(rng.uniform(0, Double(model.count)))]
        moved.nodes = moved.nodes.map { StrokeNode(x: $0.x + 3, y: $0.y, r: $0.r) }
        edit = store.replace([moved], on: page)
      } else if roll < 0.8 {
        edit = store.transform(Set((0..<4).map { _ in model[Int(rng.uniform(0, Double(model.count)))].id }), on: page, by: .translation(rng.uniform(-5, 5), rng.uniform(-5, 5)))
      } else if let earlier = history.popLast() {
        // Undo the newest kept edit (it always fits: nothing after it is in the history any more).
        let inverse = earlier.inverse
        XCTAssertTrue(inverse.fits(model), "step \(step): an undo of the newest edit fits")
        if store.apply(inverse, on: page) { apply(inverse, to: &model) }
        edit = nil
      }
      if let edit {
        apply(edit, to: &model)
        history.append(edit)
        if history.count > 50 { history.removeFirst() }
      }
      guard let strokes = store.strokes(on: page) ?? p else { continue }
      XCTAssertEqual(strokes.strokes, model, "step \(step): the list")
      if strokes.strokes != model { return }
      XCTAssertEqual(strokes.segmentCount, model.reduce(0) { $0 + $1.segmentCount }, "step \(step): segment count")
      // A mirror replaying the journal (what the GPU buffers do).
      if let pending = strokes.edits(since: mirrorSequence) {
        for e in pending { for c in e.changes.reversed() { mirror.replaceSubrange(c.index..<(c.index + c.removed.count), with: c.inserted.map { $0.id }) } }
      } else {
        mirror = strokes.strokes.map { $0.id }
      }
      mirrorSequence = strokes.journalEnd
      XCTAssertEqual(mirror, model.map { $0.id }, "step \(step): the journal replays to the list")
      if step % 50 == 0 {
        for (i, s) in model.enumerated() { XCTAssertEqual(strokes.index(of: s.id), i, "step \(step): index of \(s.id)") }
      }
      if step % 250 == 249 {
        let rect = Rect(x: rng.uniform(0, 300), y: rng.uniform(0, 300), width: rng.uniform(5, 100), height: rng.uniform(5, 100))
        let found = Set(strokes.strokeIDs(near: rect, pageSize: size))
        for s in model where s.segments.contains(where: { $0.bounds.intersects(rect) }) {
          XCTAssertTrue(found.contains(s.id), "step \(step): the grid finds every stroke that touches the rectangle")
        }
        XCTAssertTrue(found.isSubset(of: Set(model.map { $0.id })), "step \(step): the grid returns only strokes on the page")
        let fresh = StrokeStore()
        let other = PageID()
        fresh.append(contentsOf: model, to: other)
        _ = fresh.strokes(on: other)!.strokeIDs(near: rect, pageSize: size)
        XCTAssertEqual(strokes.gridEntryCount, fresh.strokes(on: other)!.gridEntryCount, "step \(step): no stale or missing grid entries")
        XCTAssertEqual(strokes.gridBuilds, 1, "step \(step): the grid was never rebuilt")
      }
    }
  }

  func testSplicingOnAPageOfTenThousandStrokesCostsTheStrokesTouched() {
    let store = StrokeStore()
    let page = PageID()
    var strokes: [Stroke] = []
    for i in 0..<10_000 {
      let x = Float(i % 500), y = Float(i / 500) * 4
      let nodes = [StrokeNode(x: x, y: y, r: 1), StrokeNode(x: x + 2, y: y, r: 1), StrokeNode(x: x + 4, y: y, r: 1)]
      strokes.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: nodes))
    }
    store.append(contentsOf: strokes, to: page)
    let p = store.strokes(on: page)!
    _ = p.strokeIDs(near: Rect(x: 0, y: 0, width: 10, height: 10), pageSize: Vec2(595, 842))
    let rounds = 100
    let started = ProcessInfo.processInfo.systemUptime
    var rng = SplitMix64(seed: 2)
    for _ in 0..<rounds {
      let id = p.strokes[Int(rng.uniform(0, 9_000))].id
      let victim = p.stroke(id)!
      store.splice([StrokeSplice(id: id, fragments: fragments(of: victim, store: store, count: 2))], on: page)
    }
    let perEdit = (ProcessInfo.processInfo.systemUptime - started) / Double(rounds) * 1000
    // The plan's budget is 1 ms per eraser batch on the Mac (release build); a debug build, which `swift test` is, is several times slower.
    XCTAssertLessThan(perEdit, 5, "a splice on a 10 000-stroke page took \(perEdit) ms")
    XCTAssertEqual(p.gridBuilds, 1)
  }
}

final class StrokeEditMergeCostTests: XCTestCase {
  /// A lasso drop of a whole page is one removal per stroke, all touching: they merge into one change in linear time (the merge copied
  /// the run at every append: 10 000 strokes took 350 ms).
  func testTenThousandTouchingChangesMergeIntoOneInLinearTime() {
    let store = StrokeStore()
    var strokes: [Stroke] = []
    for i in 0..<10_000 {
      let x = Double(i % 100), y = Double(i / 100)
      let a = StrokeNode(Vec2(x, y), radius: 1), b = StrokeNode(Vec2(x + 3, y), radius: 1)
      strokes.append(Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: StrokeChain.line(from: a, to: b)))
    }
    let changes = strokes.enumerated().map { StrokeEdit.Change(index: $0.offset, removed: [$0.element], inserted: []) }
    let started = ProcessInfo.processInfo.systemUptime
    let edit = StrokeEdit(changes: changes.reversed())
    let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
    XCTAssertEqual(edit.changes.count, 1)
    XCTAssertEqual(edit.changes[0].removed.map { $0.id }, strokes.map { $0.id })
    XCTAssertLessThan(ms, 60, "merging 10 000 touching changes took \(ms) ms")
  }
}
