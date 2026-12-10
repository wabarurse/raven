import Foundation

/// What changed on one page, in the terms a renderer needs to update only that: appended strokes
/// and a stroke that grew at its end are incremental (a GPU buffer takes them at its tail), the
/// rest reshuffle what is where, so a renderer rebuilds that page.
public enum StrokeChange: Equatable {
  /// Strokes `range` were added after the existing ones.
  case appended(range: Range<Int>)
  /// The stroke at `index` gained nodes at its end (it had `nodesBefore` before): a live stroke.
  case extended(index: Int, nodesBefore: Int)
  case removed(count: Int)
  case replaced(count: Int)
  case transformed(count: Int)
  /// Strokes were replaced by pieces in their place, or inserted at an index, or an edit was undone or redone:
  /// `removed` strokes went out and `inserted` came in (`StrokeStore.splice`, `insert`, `apply`).
  case spliced(removed: Int, inserted: Int)
  case cleared
  /// A page's strokes were read from the notebook file into the store (not an edit: nothing to save).
  case loaded(count: Int)
  /// The live stroke (one being drawn, not yet in the page) changed or was cleared. Never part of
  /// the page's buffers: the renderer draws it from its own small buffer.
  case live

  /// A mirror of the page (the GPU buffers) can take the change from the page's edit journal without a rebuild: every
  /// change but the page being cleared (its epoch changes: mirrors start again) and the live stroke (never in the page).
  public var isIncremental: Bool {
    switch self {
    case .cleared, .live: return false
    default: return true
    }
  }
}

/// Where a notebook's strokes come from when they are not in memory yet: a file read page by page. Both
/// calls may be made from any thread; the store applies the result on the main thread.
public protocol PageStrokeSource: AnyObject {
  /// Above every stroke id in the source, read or not: a store attached to it issues ids from here, so a stroke
  /// drawn before a page is read never shares an id with one on that page.
  var nextStrokeID: UInt64 { get }
  func hasStrokes(on page: PageID) -> Bool
  func readStrokes(for page: PageID) throws -> [Stroke]
}

/// Observer protocol for the store: told after a page's strokes changed. The renderer marks that
/// page's buffers (and the display link) stale; later the toolbar's undo state, thumbnails.
public protocol StrokeStoreObserver: AnyObject {
  func strokeStore(_ store: StrokeStore, page: PageID, didChange change: StrokeChange)
}

/// A stroke still being drawn: it belongs to a page, but is not in the page's stroke list (and so not
/// in the page's GPU buffers) until pen-up folds it in with `StrokeStore.commitLive`. Its nodes are
/// the whole chain as it would be if the pen lifted now, replaced on every update (a provisional tail
/// may differ from one update to the next, which is why it cannot be appended to the page).
public struct LiveStroke: Equatable {
  public var page: PageID
  public var id: StrokeID
  public var color: InkColor
  public var nodes: [StrokeNode]
  /// Counts updates, so a renderer can tell whether its copy is current.
  public var revision: UInt64

  public var stroke: Stroke { Stroke(id: id, color: color, nodes: nodes) }
}

/// A 2 x 3 affine transform of the page plane, for moving and resizing many strokes at once.
/// Radii scale by the square root of the determinant's magnitude (uniform scale and rotation keep
/// the pen's look; a skew averages).
public struct Affine2D: Equatable {
  public var a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double

  public init(a: Double = 1, b: Double = 0, c: Double = 0, d: Double = 1, tx: Double = 0, ty: Double = 0) {
    self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
  }

  public static func translation(_ dx: Double, _ dy: Double) -> Affine2D { Affine2D(tx: dx, ty: dy) }
  public static func scale(_ s: Double, about p: Vec2 = .zero) -> Affine2D {
    Affine2D(a: s, d: s, tx: p.x - s * p.x, ty: p.y - s * p.y)
  }

  public func apply(_ p: Vec2) -> Vec2 { Vec2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty) }
  public var radiusScale: Double { abs(a * d - b * c).squareRoot() }
}

/// The strokes of one page, in drawing order (later is on top), plus what makes them cheap to use and to edit:
/// a z key per stroke (so a stroke is found by id without a position table that every splice would have to renumber),
/// a spatial grid keyed by stroke and updated stroke by stroke, and a journal of the edits applied, which a GPU mirror
/// replays instead of rebuilding.
///
/// Every change goes through `apply(_ edit:)`, one pass over the list whatever the number of changes (or, for a few
/// changes, one memmove each): the cost is proportional to the strokes touched plus a memory move of the list, never a
/// rebuild of the indexes.
///
/// A reference type on purpose: a renderer holds it and compares `revision`, and appending a point
/// to the live stroke touches this object only, never a `Page` value or the document.
public final class PageStrokes {
  public let pageID: PageID
  public private(set) var strokes: [Stroke] = []
  /// Bumped by every change; a buffer built at revision n is stale at n + 1.
  public private(set) var revision: UInt64 = 0
  /// Segments of every stroke (a dot counts one): the page's instance count without edits.
  public private(set) var segmentCount = 0
  /// Bumped when the list is thrown away (`removeAll`): a mirror built before it starts again.
  public private(set) var epoch: UInt64 = 0
  /// z keys, strictly increasing, parallel to `strokes`. A key says where a stroke is in the z-order without saying how
  /// many strokes are before it, so inserting or removing strokes renumbers nothing.
  private var keys: [Int64] = []
  private var keyByID: [StrokeID: Int64] = [:]
  private var grid: SpatialGrid?
  private var journal: [StrokeEdit] = []
  private var journalStart = 0

  /// The grid's cell size, page units.
  public static let gridCellSize = 32.0
  /// The distance between the keys of consecutive appended strokes. Keys of strokes inserted between two others are
  /// spread in the gap, which halves with each nesting (24 bits leave about a dozen levels before the keys are renumbered,
  /// one pass over the page).
  static let keyStride: Int64 = 1 << 24
  /// Edits kept for mirrors; a mirror further behind starts again.
  static let journalLimit = 512
  /// An edit that takes out and brings in more strokes than this invalidates the grid (rebuilt on next use, at the idle moment) instead of patching it.
  public static let bulkEditLimit = 1024
  /// Up to this many changes an edit moves the list's tail once per change; more are applied by one merging pass.
  public static let inPlaceChangeLimit = 6

  init(pageID: PageID) { self.pageID = pageID }

  public var count: Int { strokes.count }

  // MARK: Finding strokes

  /// The stroke's place in the z-order (binary search over the keys: O(log n)).
  public func index(of id: StrokeID) -> Int? {
    guard let key = keyByID[id] else { return nil }
    var lo = 0, hi = keys.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if keys[mid] < key { lo = mid + 1 } else { hi = mid }
    }
    return lo < keys.count && keys[lo] == key ? lo : nil
  }

  public func contains(_ id: StrokeID) -> Bool { keyByID[id] != nil }

  public func stroke(_ id: StrokeID) -> Stroke? { index(of: id).map { strokes[$0] } }

  /// The stroke's z key (where it is in the z-order, independent of how many strokes are before it).
  func key(of id: StrokeID) -> Int64? { keyByID[id] }

  /// How many strokes have a key below `key` (binary search: O(log n)).
  func countOfKeys(below key: Int64) -> Int {
    var lo = 0, hi = keys.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if keys[mid] < key { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  /// Bumped when every key was renumbered (a gap ran out): keys taken before it no longer compare with keys after it.
  private(set) var renumberCount = 0

  // MARK: Spatial index (keyed by stroke)

  /// The strokes whose bounds touch the grid cells that `rect` covers (ascending by id; a superset of the strokes that
  /// touch `rect`). The grid is built on first use and then follows every edit stroke by stroke. Items are the low 32 bits
  /// of the id (ids count up from 1: a notebook would need four billion strokes to wrap).
  public func strokeIDs(near rect: Rect, pageSize: Vec2) -> [StrokeID] {
    strokeIDs(in: cellRange(for: rect, pageSize: pageSize), pageSize: pageSize)
  }

  public func strokeIDs(in range: SpatialGrid.CellRange, pageSize: Vec2) -> [StrokeID] {
    ensureGrid(pageSize: pageSize)
    guard let grid else { return [] }
    var out: [StrokeID] = []
    for item in grid.items(in: range) {
      let id = StrokeID(UInt64(item))
      if keyByID[id] != nil { out.append(id) }
    }
    return out
  }

  /// Geometry only: never builds the grid (a page drawn whole, at or near the fit, never needs it).
  public func cellRange(for rect: Rect, pageSize: Vec2) -> SpatialGrid.CellRange {
    SpatialGrid.cellRange(for: rect, size: pageSize, cellSize: Self.gridCellSize)
  }

  public func gridCellCount(pageSize: Vec2) -> Int {
    let (columns, rows) = SpatialGrid.dimensions(size: pageSize, cellSize: Self.gridCellSize)
    return columns * rows
  }

  /// Builds the grid now if the page has none (true if it built it): the idle moment's work, so the first eraser touch on
  /// a page of thousands of strokes does not pay for it inside a frame (3 ms on a Mac for 10 000 strokes, about 10 on an A12X).
  @discardableResult
  public func prepareGrid(pageSize: Vec2) -> Bool {
    if let g = grid, g.size == pageSize { return false }
    ensureGrid(pageSize: pageSize)
    return true
  }

  /// Entries in the grid (0 if it was never built): for memory accounting.
  public var gridEntryCount: Int { grid?.entryCount ?? 0 }
  public var hasGrid: Bool { grid != nil }
  /// How many times the grid was built from scratch (an edit never does it).
  public private(set) var gridBuilds = 0

  private func ensureGrid(pageSize: Vec2) {
    if let g = grid, g.size == pageSize { return }
    var g = SpatialGrid(size: pageSize, cellSize: Self.gridCellSize)
    for stroke in strokes { Self.insert(stroke, into: &g) }
    grid = g
    gridBuilds += 1
  }

  private static func gridItem(_ id: StrokeID) -> UInt32 { UInt32(truncatingIfNeeded: id.raw) }

  private static func insert(_ stroke: Stroke, into g: inout SpatialGrid) {
    let item = gridItem(stroke.id)
    for i in 0..<stroke.segmentCount { g.insertConsecutive(item, bounds: stroke.segment(i).bounds) }
  }

  private static func remove(_ stroke: Stroke, from g: inout SpatialGrid) {
    let item = gridItem(stroke.id)
    for i in 0..<stroke.segmentCount { g.remove(item, bounds: stroke.segment(i).bounds) }
  }

  // MARK: The journal

  /// How many edits have been applied since the epoch began (a mirror remembers it).
  public var journalEnd: Int { journalStart + journal.count }

  /// The edits from sequence number `sequence` on, or nil if they are no longer kept (the mirror starts again).
  public func edits(since sequence: Int) -> ArraySlice<StrokeEdit>? {
    guard sequence >= journalStart, sequence <= journalEnd else { return nil }
    return journal[(sequence - journalStart)...]
  }

  // MARK: Building edits (the store applies and announces them)

  func appendEdit(_ new: [Stroke]) -> StrokeEdit {
    StrokeEdit(changes: [.init(index: strokes.count, removed: [], inserted: new)])
  }

  func spliceEdit(_ splices: [StrokeSplice]) -> StrokeEdit {
    var seen = Set<StrokeID>()
    var changes: [StrokeEdit.Change] = []
    for splice in splices where seen.insert(splice.id).inserted {
      guard let i = index(of: splice.id) else { continue }
      changes.append(.init(index: i, removed: [strokes[i]], inserted: splice.fragments))
    }
    return StrokeEdit(changes: changes)
  }

  func insertEdit(_ new: [Stroke], at index: Int) -> StrokeEdit {
    StrokeEdit(changes: [.init(index: min(max(index, 0), strokes.count), removed: [], inserted: new)])
  }

  func removeEdit(_ ids: Set<StrokeID>) -> StrokeEdit {
    var changes: [StrokeEdit.Change] = []
    for id in ids { if let i = index(of: id) { changes.append(.init(index: i, removed: [strokes[i]], inserted: [])) } }
    return StrokeEdit(changes: changes)
  }

  func replaceEdit(_ new: [Stroke]) -> StrokeEdit {
    var changes: [StrokeEdit.Change] = []
    for stroke in new { if let i = index(of: stroke.id) { changes.append(.init(index: i, removed: [strokes[i]], inserted: [stroke])) } }
    return StrokeEdit(changes: changes)
  }

  func transformEdit(_ ids: Set<StrokeID>, by t: Affine2D) -> StrokeEdit {
    let rs = Float(t.radiusScale)
    var changes: [StrokeEdit.Change] = []
    for id in ids {
      guard let i = index(of: id) else { continue }
      var moved = strokes[i]
      for n in moved.nodes.indices {
        let p = t.apply(moved.nodes[n].point)
        moved.nodes[n] = StrokeNode(x: Float(p.x), y: Float(p.y), r: moved.nodes[n].r * rs)
      }
      changes.append(.init(index: i, removed: [strokes[i]], inserted: [moved]))
    }
    return StrokeEdit(changes: changes)
  }

  func extendEdit(_ id: StrokeID, with nodes: [StrokeNode]) -> (edit: StrokeEdit, index: Int, nodesBefore: Int)? {
    guard let i = index(of: id), !nodes.isEmpty else { return nil }
    var grown = strokes[i]
    grown.nodes.append(contentsOf: nodes)
    return (StrokeEdit(changes: [.init(index: i, removed: [strokes[i]], inserted: [grown])]), i, strokes[i].nodes.count)
  }

  // MARK: Applying an edit

  /// Applies `edit` if it fits the list (false, and nothing changed, if it does not: an undo against a page that moved on).
  @discardableResult
  func apply(_ edit: StrokeEdit) -> Bool {
    guard edit.fits(strokes) else { return false }
    guard !edit.isEmpty else { return true }

    // Keys first (they need the list as it was), then the grid, the id map and the counts.
    var fresh: [[Int64]] = []
    fresh.reserveCapacity(edit.changes.count)
    var needsRenumber = false
    for c in edit.changes {
      let samePlaces = c.removed.count == c.inserted.count && zip(c.removed, c.inserted).allSatisfy { $0.id == $1.id }
      if samePlaces {
        fresh.append(Array(keys[c.index..<c.end]))
      } else if let made = Self.keys(count: c.inserted.count, after: c.index > 0 ? keys[c.index - 1] : nil, before: c.end < keys.count ? keys[c.end] : nil) {
        fresh.append(made)
      } else {
        fresh.append(Array(repeating: 0, count: c.inserted.count))
        needsRenumber = true
      }
    }
    // A bulk edit (a lasso drop of thousands of strokes) throws the grid away instead of updating it stroke by stroke: removing a stroke
    // scans its cells' lists (100 entries or more on a dense page), which costs more than a frame. It is rebuilt at the idle moment.
    if edit.removedCount + edit.insertedCount > Self.bulkEditLimit { grid = nil }
    for c in edit.changes {
      for stroke in c.removed {
        keyByID.removeValue(forKey: stroke.id)
        segmentCount -= stroke.segmentCount
        if grid != nil { Self.remove(stroke, from: &grid!) }
      }
    }
    for (c, k) in zip(edit.changes, fresh) {
      for (stroke, key) in zip(c.inserted, k) {
        keyByID[stroke.id] = key
        segmentCount += stroke.segmentCount
        if grid != nil { Self.insert(stroke, into: &grid!) }
      }
    }

    if edit.changes.count <= Self.inPlaceChangeLimit {
      for (c, k) in zip(edit.changes, fresh).reversed() {
        strokes.replaceSubrange(c.index..<c.end, with: c.inserted)
        keys.replaceSubrange(c.index..<c.end, with: k)
      }
    } else {
      var newStrokes: [Stroke] = []
      var newKeys: [Int64] = []
      newStrokes.reserveCapacity(strokes.count + edit.insertedCount - edit.removedCount)
      newKeys.reserveCapacity(newStrokes.capacity)
      var cursor = 0
      for (c, k) in zip(edit.changes, fresh) {
        newStrokes.append(contentsOf: strokes[cursor..<c.index])
        newKeys.append(contentsOf: keys[cursor..<c.index])
        newStrokes.append(contentsOf: c.inserted)
        newKeys.append(contentsOf: k)
        cursor = c.end
      }
      newStrokes.append(contentsOf: strokes[cursor...])
      newKeys.append(contentsOf: keys[cursor...])
      strokes = newStrokes
      keys = newKeys
    }
    if needsRenumber { renumber() }
    revision += 1
    journal.append(edit)
    if journal.count > Self.journalLimit {
      let drop = journal.count / 2
      journal.removeFirst(drop)
      journalStart += drop
    }
    return true
  }

  /// `count` keys strictly between `lower` and `upper` (either may be absent), evenly spread; nil if the gap is too small.
  static func keys(count: Int, after lower: Int64?, before upper: Int64?) -> [Int64]? {
    guard count > 0 else { return [] }
    switch (lower, upper) {
    case (nil, nil): return (1...count).map { Int64($0) * keyStride }
    case (let lo?, nil): return (1...count).map { lo + Int64($0) * keyStride }
    case (nil, let hi?): return (1...count).map { hi - Int64(count + 1 - $0) * keyStride }
    case (let lo?, let hi?):
      let gap = hi - lo
      guard gap > Int64(count) else { return nil }
      return (1...count).map { lo + gap * Int64($0) / Int64(count + 1) }
    }
  }

  /// Fresh, evenly spaced keys for the whole list (when a gap ran out).
  private func renumber() {
    renumberCount += 1
    keys = strokes.indices.map { Int64($0 + 1) * Self.keyStride }
    keyByID.removeAll(keepingCapacity: true)
    for (stroke, key) in zip(strokes, keys) { keyByID[stroke.id] = key }
  }

  /// Throws everything away (the journal starts over: mirrors rebuild).
  func removeAll() -> Int {
    let n = strokes.count
    strokes.removeAll()
    keys.removeAll()
    keyByID.removeAll()
    grid = nil
    segmentCount = 0
    journal.removeAll()
    journalStart = 0
    epoch += 1
    revision += 1
    return n
  }
}

/// Every page's strokes, keyed by `PageID` (never inside the `Page` value: review O6), with change
/// notification per page.
///
/// Built for what the later steps do to it. The pen appends a node at a time to the last stroke
/// (`extend`: O(1), announced as an incremental change). The eraser and the lasso remove, replace
/// and transform many strokes in one call (`remove`, `replace`, `transform`: one pass, one
/// notification). Undo is the inverse call. Main thread only.
public final class StrokeStore {
  private var pages: [PageID: PageStrokes] = [:]
  private var pageObservers: [PageID: ObserverList<StrokeStoreObserver>] = [:]
  private var nextID: UInt64 = 1
  /// Told about every page's changes.
  public let observers = ObserverList<StrokeStoreObserver>()
  /// The stroke being drawn, if any (at most one: one pen).
  public private(set) var live: LiveStroke?
  private var liveRevision: UInt64 = 0

  // Lazy loading (a notebook opened from disk): pages whose strokes are in memory (or known to have none),
  // and those being read on the load queue.
  public private(set) var source: PageStrokeSource?
  private var settled: Set<PageID> = []
  private var loading: Set<PageID> = []
  /// Pages the source could not read (damaged files): they show empty and are listed for the HUD.
  public private(set) var unreadablePages: Set<PageID> = []
  private let loadQueue = DispatchQueue(label: "ink.page-load", qos: .userInitiated)
  private let applyQueue: DispatchQueue

  /// `applyQueue` is where asynchronous loads land (the main queue; a test may pass another it drains).
  public init(applyQueue: DispatchQueue = .main) { self.applyQueue = applyQueue }

  // MARK: Lazy loading

  /// Attaches a notebook's file: its pages are read on demand (`ensureLoaded`, `prefetch`), nothing now.
  public func attach(source: PageStrokeSource) {
    removeAll()
    self.source = source
    nextID = max(nextID, source.nextStrokeID)
  }

  public func isLoaded(_ page: PageID) -> Bool { source == nil || settled.contains(page) }

  /// Reads the page's strokes now (on this thread) if they are not in memory. Every reader and writer of a
  /// page's strokes calls this first, so the first touch of a page always sees the whole page.
  public func ensureLoaded(_ page: PageID) {
    guard let source, !settled.contains(page) else { return }
    settled.insert(page)
    guard source.hasStrokes(on: page) else { return }
    do {
      insertLoaded(try source.readStrokes(for: page), on: page)
    } catch {
      unreadablePages.insert(page)
    }
  }

  /// Reads these pages' strokes on a background queue, one after another, and applies each on the main
  /// queue (for the pages about to scroll into view). Pages already in memory or on their way are skipped.
  public func prefetch(_ pages: [PageID], completion: (() -> Void)? = nil) {
    guard let source else { return }
    let wanted = pages.filter { !settled.contains($0) && !loading.contains($0) && source.hasStrokes(on: $0) }
    for page in wanted {
      loading.insert(page)
      loadQueue.async { [weak self] in
        let result = Result { try source.readStrokes(for: page) }
        self?.applyQueue.async {
          guard let self else { return }
          self.loading.remove(page)
          guard self.source === source, !self.settled.contains(page) else { completion?(); return }
          self.settled.insert(page)
          switch result {
          case .success(let strokes): self.insertLoaded(strokes, on: page)
          case .failure: self.unreadablePages.insert(page)
          }
          completion?()
        }
      }
    }
  }

  private func insertLoaded(_ strokes: [Stroke], on page: PageID) {
    guard !strokes.isEmpty else { return }
    for stroke in strokes { nextID = max(nextID, stroke.id.raw + 1) }
    let target = pageStrokes(creating: page)
    target.apply(target.appendEdit(strokes))
    announce(.loaded(count: strokes.count), on: page)
  }

  // MARK: Reading

  /// The page's strokes, or nil if it never had any (nothing is allocated for an empty page).
  public func strokes(on page: PageID) -> PageStrokes? { pages[page] }

  public func strokeCount(on page: PageID) -> Int { pages[page]?.count ?? 0 }
  public func segmentCount(on page: PageID) -> Int { pages[page]?.segmentCount ?? 0 }
  public var pagesWithStrokes: [PageID] { pages.filter { $0.value.count > 0 }.map { $0.key } }
  public var totalStrokeCount: Int { pages.values.reduce(0) { $0 + $1.count } }

  /// A fresh id: unique across the store, and above every id appended so far.
  public func makeStrokeID() -> StrokeID {
    defer { nextID += 1 }
    return StrokeID(nextID)
  }

  // MARK: Observing

  /// Told about this page's changes only: a layer that draws one page does not hear the others.
  public func addObserver(_ observer: StrokeStoreObserver, for page: PageID) {
    let list = pageObservers[page] ?? ObserverList<StrokeStoreObserver>()
    list.add(observer)
    pageObservers[page] = list
  }

  public func removeObserver(_ observer: StrokeStoreObserver, for page: PageID) {
    pageObservers[page]?.remove(observer)
  }

  // MARK: Changing

  @discardableResult
  public func append(_ stroke: Stroke, to page: PageID) -> Range<Int> { append(contentsOf: [stroke], to: page) }

  @discardableResult
  public func append(contentsOf new: [Stroke], to page: PageID) -> Range<Int> {
    guard !new.isEmpty else { return 0..<0 }
    ensureLoaded(page)
    for stroke in new { nextID = max(nextID, stroke.id.raw + 1) }
    let target = pageStrokes(creating: page)
    let first = target.count
    target.apply(target.appendEdit(new))
    let range = first..<(first + new.count)
    announce(.appended(range: range), on: page)
    return range
  }

  /// The live stroke grew: `nodes` (a control node and an end node, normally) go onto its end.
  public func extend(_ id: StrokeID, on page: PageID, with nodes: [StrokeNode]) {
    ensureLoaded(page)
    guard let target = pages[page], let grown = target.extendEdit(id, with: nodes), target.apply(grown.edit) else { return }
    announce(.extended(index: grown.index, nodesBefore: grown.nodesBefore), on: page)
  }

  // MARK: The live stroke

  /// Sets (or replaces) the stroke being drawn on `page`. Costs the renderer's copy of the nodes and
  /// nothing else: no page buffer, index or grid is touched.
  public func setLive(page: PageID, id: StrokeID, color: InkColor, nodes: [StrokeNode]) {
    let previous = live?.page
    liveRevision += 1
    live = LiveStroke(page: page, id: id, color: color, nodes: nodes, revision: liveRevision)
    if let previous, previous != page { announce(.live, on: previous) }
    announce(.live, on: page)
  }

  /// Drops the live stroke without keeping it (a cancelled stroke).
  public func clearLive() {
    guard let old = live else { return }
    live = nil
    announce(.live, on: old.page)
  }

  /// Pen-up: the live stroke is replaced by `stroke` in the page's own list. The live stroke is
  /// cleared before the append is announced, and both happen before the next frame, so that frame
  /// draws the page's buffers with the stroke in them and no live copy: the same instances in the
  /// same order, nothing visibly changes.
  @discardableResult
  public func commitLive(_ stroke: Stroke, to page: PageID) -> Range<Int> {
    let old = live
    live = nil
    if let old { announce(.live, on: old.page) }
    return append(stroke, to: page)
  }

  /// Takes strokes out of the page. The returned edit puts them back (`apply(edit.inverse)`).
  @discardableResult
  public func remove(_ ids: Set<StrokeID>, from page: PageID) -> StrokeEdit? {
    ensureLoaded(page)
    guard let target = pages[page] else { return nil }
    let edit = target.removeEdit(ids)
    guard !edit.isEmpty, target.apply(edit) else { return nil }
    announce(.removed(count: edit.removedCount), on: page)
    return edit
  }

  /// Swaps in new versions of existing strokes (matched by id), keeping their place in the order.
  @discardableResult
  public func replace(_ strokes: [Stroke], on page: PageID) -> StrokeEdit? {
    ensureLoaded(page)
    guard let target = pages[page] else { return nil }
    let edit = target.replaceEdit(strokes)
    guard !edit.isEmpty, target.apply(edit) else { return nil }
    announce(.replaced(count: edit.removedCount), on: page)
    return edit
  }

  @discardableResult
  public func transform(_ ids: Set<StrokeID>, on page: PageID, by t: Affine2D) -> StrokeEdit? {
    ensureLoaded(page)
    guard let target = pages[page] else { return nil }
    let edit = target.transformEdit(ids, by: t)
    guard !edit.isEmpty, target.apply(edit) else { return nil }
    announce(.transformed(count: edit.removedCount), on: page)
    return edit
  }

  /// Replaces each named stroke by its fragments, in its place in the z-order: one atomic edit (one change notification, and
  /// the renderer applies it in one frame), so no frame shows the stroke gone and its pieces not yet there. Strokes that
  /// are not on the page are skipped. Returns the edit (its `inverse` restores the originals, ids and places), or nil if
  /// nothing changed. Cost: O(strokes spliced) plus one memory move of the list, whatever the page's size.
  @discardableResult
  public func splice(_ splices: [StrokeSplice], on page: PageID) -> StrokeEdit? {
    ensureLoaded(page)
    guard let target = pages[page] else { return nil }
    let edit = target.spliceEdit(splices)
    for splice in splices { for f in splice.fragments { nextID = max(nextID, f.id.raw + 1) } }
    guard !edit.isEmpty, target.apply(edit) else { return nil }
    announce(.spliced(removed: edit.removedCount, inserted: edit.insertedCount), on: page)
    return edit
  }

  /// Inserts strokes at position `index` of the page's z-order (clamped into the list).
  @discardableResult
  public func insert(_ strokes: [Stroke], at index: Int, on page: PageID) -> StrokeEdit? {
    guard !strokes.isEmpty else { return nil }
    ensureLoaded(page)
    for stroke in strokes { nextID = max(nextID, stroke.id.raw + 1) }
    let target = pageStrokes(creating: page)
    let edit = target.insertEdit(strokes, at: index)
    guard target.apply(edit) else { return nil }
    announce(.spliced(removed: 0, inserted: strokes.count), on: page)
    return edit
  }

  /// Applies an edit made earlier (its `inverse` to undo it, the edit itself to redo it). False, and nothing changed, if it
  /// no longer fits the page.
  @discardableResult
  public func apply(_ edit: StrokeEdit, on page: PageID) -> Bool {
    ensureLoaded(page)
    guard !edit.isEmpty else { return true }
    let target = pageStrokes(creating: page)
    guard target.apply(edit) else { return false }
    for id in edit.insertedIDs { nextID = max(nextID, id.raw + 1) }
    announce(.spliced(removed: edit.removedCount, inserted: edit.insertedCount), on: page)
    return true
  }

  public func removeAll(on page: PageID) {
    ensureLoaded(page)
    guard let strokes = pages[page], strokes.count > 0 else { return }
    _ = strokes.removeAll()
    announce(.cleared, on: page)
  }

  /// Every page (loading another notebook).
  public func removeAll() {
    clearLive()
    for id in pagesWithStrokes { removeAll(on: id) }
    pages.removeAll()
    source = nil
    settled.removeAll()
    loading.removeAll()
    unreadablePages.removeAll()
  }

  private func pageStrokes(creating page: PageID) -> PageStrokes {
    if let existing = pages[page] { return existing }
    let made = PageStrokes(pageID: page)
    pages[page] = made
    return made
  }

  private func announce(_ change: StrokeChange, on page: PageID) {
    pageObservers[page]?.notify { $0.strokeStore(self, page: page, didChange: change) }
    observers.notify { $0.strokeStore(self, page: page, didChange: change) }
  }
}
