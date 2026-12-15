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
  case cleared
  /// A page's strokes were read from the notebook file into the store (not an edit: nothing to save).
  case loaded(count: Int)
  /// The live stroke (one being drawn, not yet in the page) changed or was cleared. Never part of
  /// the page's buffers: the renderer draws it from its own small buffer.
  case live

  /// A buffer built from the page before the change can take the change at its tail.
  public var isIncremental: Bool {
    switch self {
    case .appended, .extended, .loaded: return true
    default: return false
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

/// The strokes of one page, in drawing order (later is on top), plus what makes them cheap to use:
/// a revision counter, where each stroke's segments start in the page's segment numbering, a map
/// from id to position, and a lazily built spatial grid over the segments.
///
/// A reference type on purpose: a renderer holds it and compares `revision`, and appending a point
/// to the live stroke touches this object only, never a `Page` value or the document.
public final class PageStrokes {
  public let pageID: PageID
  public private(set) var strokes: [Stroke] = []
  /// Bumped by every change; a buffer built at revision n is stale at n + 1.
  public private(set) var revision: UInt64 = 0
  /// `segmentOffsets[i]` is the number of segments before stroke i; the last entry is the total.
  public private(set) var segmentOffsets: [Int] = [0]
  private var indexByID: [StrokeID: Int] = [:]
  private var grid: SpatialGrid?

  /// The grid's cell size, page units.
  public static let gridCellSize = 32.0

  init(pageID: PageID) { self.pageID = pageID }

  public var count: Int { strokes.count }
  public var segmentCount: Int { segmentOffsets[segmentOffsets.count - 1] }
  public func index(of id: StrokeID) -> Int? { indexByID[id] }
  public func stroke(_ id: StrokeID) -> Stroke? { indexByID[id].map { strokes[$0] } }

  /// The stroke a page-wide segment number belongs to, and the segment's number inside it.
  public func locate(segment n: Int) -> (stroke: Int, segment: Int)? {
    guard n >= 0, n < segmentCount else { return nil }
    var lo = 0, hi = strokes.count - 1
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      if segmentOffsets[mid] <= n { lo = mid } else { hi = mid - 1 }
    }
    return (lo, n - segmentOffsets[lo])
  }

  // MARK: Spatial index

  /// The page-wide segment numbers whose bounds touch the grid cells that `rect` covers
  /// (ascending, each once; a superset of the segments that touch `rect`).
  public func segments(near rect: Rect, pageSize: Vec2) -> [UInt32] {
    ensureGrid(pageSize: pageSize)
    guard let grid else { return [] }
    return grid.items(in: rect)
  }

  /// Geometry only: never builds the grid (a page drawn whole, at or near the fit, never needs it).
  public func cellRange(for rect: Rect, pageSize: Vec2) -> SpatialGrid.CellRange {
    SpatialGrid.cellRange(for: rect, size: pageSize, cellSize: Self.gridCellSize)
  }

  public func segments(in range: SpatialGrid.CellRange, pageSize: Vec2) -> [UInt32] {
    ensureGrid(pageSize: pageSize)
    return grid?.items(in: range) ?? []
  }

  public func gridCellCount(pageSize: Vec2) -> Int {
    let (columns, rows) = SpatialGrid.dimensions(size: pageSize, cellSize: Self.gridCellSize)
    return columns * rows
  }

  /// Entries in the grid (0 if it was never built): for memory accounting.
  public var gridEntryCount: Int { grid?.entryCount ?? 0 }

  private func ensureGrid(pageSize: Vec2) {
    if let g = grid, g.size == pageSize { return }
    var g = SpatialGrid(size: pageSize, cellSize: Self.gridCellSize)
    for (i, stroke) in strokes.enumerated() { Self.insert(stroke, firstSegment: segmentOffsets[i], skipping: 0, into: &g) }
    grid = g
  }

  private static func insert(_ stroke: Stroke, firstSegment: Int, skipping: Int, into g: inout SpatialGrid) {
    for s in skipping..<stroke.segmentCount {
      g.insert(UInt32(firstSegment + s), bounds: stroke.segment(s).bounds)
    }
  }

  // MARK: Mutation (through the store, which notifies)

  func append(_ new: [Stroke]) -> Range<Int> {
    let first = strokes.count
    for stroke in new {
      indexByID[stroke.id] = strokes.count
      strokes.append(stroke)
      let start = segmentOffsets[segmentOffsets.count - 1]
      segmentOffsets.append(start + stroke.segmentCount)
      if var g = grid {
        grid = nil   // so the grid's storage is uniquely referenced while it is edited
        Self.insert(stroke, firstSegment: start, skipping: 0, into: &g)
        grid = g
      }
    }
    revision += 1
    return first..<strokes.count
  }

  func extend(_ id: StrokeID, with nodes: [StrokeNode]) -> (index: Int, nodesBefore: Int)? {
    guard let i = indexByID[id], !nodes.isEmpty else { return nil }
    let before = strokes[i].nodes.count
    let segmentsBefore = strokes[i].segmentCount
    strokes[i].nodes.append(contentsOf: nodes)
    let segmentsAfter = strokes[i].segmentCount
    revision += 1
    if i == strokes.count - 1 {
      segmentOffsets[segmentOffsets.count - 1] = segmentOffsets[i] + segmentsAfter
      if var g = grid {
        grid = nil
        // A dot (one node) that grows becomes a chain: its one segment is replaced, so rebuild then.
        if before == 1 { grid = nil } else {
          Self.insert(strokes[i], firstSegment: segmentOffsets[i], skipping: segmentsBefore, into: &g)
          grid = g
        }
      }
    } else {
      rebuildIndexes()
    }
    return (i, before)
  }

  func remove(_ ids: Set<StrokeID>) -> Int {
    let before = strokes.count
    strokes.removeAll { ids.contains($0.id) }
    rebuildIndexes()
    revision += 1
    return before - strokes.count
  }

  func replace(_ new: [Stroke]) -> Int {
    var done = 0
    for stroke in new {
      if let i = indexByID[stroke.id] { strokes[i] = stroke; done += 1 }
    }
    rebuildIndexes()
    revision += 1
    return done
  }

  func transform(_ ids: Set<StrokeID>, by t: Affine2D) -> Int {
    var done = 0
    let rs = Float(t.radiusScale)
    for i in strokes.indices where ids.contains(strokes[i].id) {
      for n in strokes[i].nodes.indices {
        let p = t.apply(strokes[i].nodes[n].point)
        strokes[i].nodes[n] = StrokeNode(x: Float(p.x), y: Float(p.y), r: strokes[i].nodes[n].r * rs)
      }
      done += 1
    }
    rebuildIndexes()
    revision += 1
    return done
  }

  func removeAll() -> Int {
    let n = strokes.count
    strokes.removeAll()
    rebuildIndexes()
    revision += 1
    return n
  }

  private func rebuildIndexes() {
    indexByID.removeAll(keepingCapacity: true)
    segmentOffsets.removeAll(keepingCapacity: true)
    segmentOffsets.append(0)
    for (i, stroke) in strokes.enumerated() {
      indexByID[stroke.id] = i
      segmentOffsets.append(segmentOffsets[i] + stroke.segmentCount)
    }
    grid = nil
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
    _ = pageStrokes(creating: page).append(strokes)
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
    let range = pageStrokes(creating: page).append(new)
    announce(.appended(range: range), on: page)
    return range
  }

  /// The live stroke grew: `nodes` (a control node and an end node, normally) go onto its end.
  public func extend(_ id: StrokeID, on page: PageID, with nodes: [StrokeNode]) {
    ensureLoaded(page)
    guard let result = pages[page]?.extend(id, with: nodes) else { return }
    announce(.extended(index: result.index, nodesBefore: result.nodesBefore), on: page)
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

  public func remove(_ ids: Set<StrokeID>, from page: PageID) {
    ensureLoaded(page)
    guard let count = pages[page]?.remove(ids), count > 0 else { return }
    announce(.removed(count: count), on: page)
  }

  /// Swaps in new versions of existing strokes (matched by id), keeping their place in the order.
  public func replace(_ strokes: [Stroke], on page: PageID) {
    ensureLoaded(page)
    guard let count = pages[page]?.replace(strokes), count > 0 else { return }
    announce(.replaced(count: count), on: page)
  }

  public func transform(_ ids: Set<StrokeID>, on page: PageID, by t: Affine2D) {
    ensureLoaded(page)
    guard let count = pages[page]?.transform(ids, by: t), count > 0 else { return }
    announce(.transformed(count: count), on: page)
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
