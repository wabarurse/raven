import Foundation
import Metal
import InkCore

/// What the GPU side counts across pages and frames (a reference type shared by every page's buffers and the resources).
final class BufferCounters {
  /// Whole-page builds: the first of a page, a restart after a clear or a journal that fell behind (not compactions).
  var rebuilds = 0
  var compactions = 0
  /// Edits (a splice, an insert, an undo) taken from the journal into the instance buffer.
  var editsApplied = 0
}

/// A ring of small buffers for lists of instance numbers that are rewritten from time to time (a page's draw order, the
/// window of cells in view): each write lands in the next buffer, so bytes a frame in flight is reading are never
/// overwritten. Four slots are more than the frames a layer can have in flight (three drawables at most, and
/// `nextDrawable` blocks before a fourth could start), as for `LiveStrokeBuffer`.
final class IndexRing {
  static let slots = 4
  private let device: MTLDevice
  private let label: String
  private var ring: [MTLBuffer?] = Array(repeating: nil, count: IndexRing.slots)
  private var next = 0

  init(device: MTLDevice, label: String) {
    self.device = device
    self.label = label
  }

  /// Copies `values` into the next buffer of the ring (grown when it is too small) and returns it.
  func write(_ values: [UInt32]) -> MTLBuffer? {
    guard !values.isEmpty else { return nil }
    let slot = next
    next = (next + 1) % Self.slots
    let needed = values.count * MemoryLayout<UInt32>.stride
    if ring[slot] == nil || ring[slot]!.length < needed {
      guard let made = device.makeBuffer(length: max(needed * 5 / 4, 4096), options: .storageModeShared) else { return nil }
      made.label = "\(label) \(slot)"
      ring[slot] = made
    }
    guard let buffer = ring[slot] else { return nil }
    values.withUnsafeBytes { _ = memcpy(buffer.contents(), $0.baseAddress!, needed) }
    return buffer
  }

  var gpuBytes: Int { ring.reduce(0) { $0 + ($1?.length ?? 0) } }
}

/// The GPU side of one page's strokes: an instance buffer (one 44-byte record per segment) that is only ever appended to,
/// a record of where each stroke's instances are, and, when the page has been edited, a draw order list.
///
/// **An edit never rewrites an instance.** The page keeps a journal of the edits applied to it (`PageStrokes.edits`); this
/// mirror replays the ones it has not seen when a frame is about to draw the page. Strokes that come in (the pieces of a cut
/// stroke, a stroke an undo puts back) are written at the tail of the instance buffer; strokes that go out are dropped from
/// the `runs` (their instances stay in the buffer, dead, drawn by nothing). Cost: the instances of the strokes that came in,
/// plus one memory move of the page's run list: proportional to the strokes touched, not to the page.
///
/// **z-order.** A page nobody has edited (strokes only appended: `isPristine`) draws instances 0..<written in order. An edited
/// page draws through an index list in z-order, with the same vertex code, so a piece lands exactly where the stroke it replaces
/// was in the stack. The list is PERSISTENT: it is built once from the runs (the first edit that is not an append) and from then
/// on every edit patches it in place, exactly as the edit patches `runs` (`orderStart` says where each run's first index is in it),
/// so an edited frame costs the instances that came in and went out, plus the two memory moves a contiguous list needs (the
/// tail of the list in the patch, the list into the next buffer of a ring so a frame in flight never reads bytes being
/// written: 4 bytes per live instance, 18 us at 90 000 instances on a Mac). Before this the list was rebuilt element by
/// element from the runs in every edited frame (0.14 ms at 10 000 strokes on a Mac).
///
/// **Hidden strokes** (`setHidden`): a lasso selection that is being moved is drawn by the selection layer; its strokes stay in
/// the page and in the instance buffer but are left out of the draw list. A page with hidden strokes builds its list from the
/// runs (the hidden positions skipped) when the hidden set or the page changes, and does not patch it: those are single user
/// actions (lift, drop, undo), never one edit per frame.
///
/// **Atomic.** All the edits since the last frame are applied in `update`, on the thread that encodes the frame, before the
/// page's draw is encoded: a frame shows the page before them or after them, never a stroke gone with its pieces not there.
/// **Memory.** Dead instances stay until `compact` (the resources call it when the display is idle, never inside a frame the
/// user can see): it writes a new buffer and the old one lives on in the frames still reading it.
///
/// Why a draw never races a write. Bytes a frame in flight may read are never overwritten: appends go past the instances every
/// earlier frame used, the index lists are rings, and a rebuild or a growth is a new MTLBuffer.
final class PageStrokeBuffers {
  struct Run: Equatable {
    var start: UInt32
    var count: UInt32
  }

  /// What `drawPlan` hands the encoder: every instance in order, or the instances in `indices`.
  struct DrawPlan {
    var listed: Bool
    var indices: MTLBuffer?
    var count: Int
  }

  private let device: MTLDevice
  private let counters: BufferCounters
  private(set) var instances: MTLBuffer?
  /// Instances written, dead ones included.
  private(set) var instanceCount = 0
  private var capacity = 0
  /// Where each stroke's instances are, parallel to the page's strokes (z-order).
  private var runs: [Run] = []
  /// Instances nothing draws any more (strokes cut or erased): freed by `compact`.
  private(set) var deadInstances = 0
  /// Instances 0..<instanceCount are the page's, in z-order: no edit other than appends has happened since the last build.
  private(set) var isPristine = true
  /// Set to force a rebuild before the next draw.
  var isStale = true
  private var epoch: UInt64 = 0
  private var sequence = 0
  /// The draw list: instance indices in z-order, hidden strokes left out. Valid when `orderValid`.
  private(set) var order: [UInt32] = []
  /// Parallel to `runs`: where each run's first index is in `order` (empty while strokes are hidden: a list with holes is never patched).
  private(set) var orderStart: [Int] = []
  private var orderValid = false
  /// `order` changed since it was copied into the ring.
  private var orderUploadNeeded = true
  private let orderRing: IndexRing
  private var orderBuffer: MTLBuffer?
  /// Whole-list builds from the runs, and list elements written or removed by patches (tests and the HUD: an edit must not move the first).
  private(set) var orderBuilds = 0
  private(set) var orderElementsPatched = 0
  /// Strokes the selection layer draws instead of the page.
  private(set) var hidden: Set<StrokeID> = []
  private var hiddenRevision = 0
  private var hiddenSource = Int.min

  private var window: MTLBuffer?
  private var windowCount = 0
  private var windowRange: SpatialGrid.CellRange?
  private var windowRevision: UInt64 = 0
  private var windowHiddenRevision = -1
  private var windowPageSize = Vec2.zero
  private let windowRing: IndexRing

  /// The frame this page was last drawn in (for evicting the least recently used).
  var lastUsedFrame: UInt64 = 0

  init(device: MTLDevice, counters: BufferCounters = BufferCounters()) {
    self.device = device
    self.counters = counters
    orderRing = IndexRing(device: device, label: "stroke order")
    windowRing = IndexRing(device: device, label: "stroke window")
  }

  var gpuBytes: Int { (instances?.length ?? 0) + orderRing.gpuBytes + windowRing.gpuBytes }
  /// The runs, for tests (where each stroke's instances are).
  var runsForTesting: [Run] { runs }
  /// Instances something draws.
  var liveInstanceCount: Int { instanceCount - deadInstances }
  var runCount: Int { runs.count }

  // MARK: Following the page

  /// Brings the mirror up to date with the page: replays the journal, or builds from scratch when it cannot (the first time,
  /// after the page was cleared, when it fell too far behind).
  func update(from strokes: PageStrokes) {
    if isStale || instances == nil || epoch != strokes.epoch { build(from: strokes); counters.rebuilds += 1; return }
    guard sequence != strokes.journalEnd else { return }
    guard let pending = strokes.edits(since: sequence) else { build(from: strokes); counters.rebuilds += 1; return }
    for edit in pending where !apply(edit) { build(from: strokes); counters.rebuilds += 1; return }
    sequence = strokes.journalEnd
    // A mirror that disagrees with the page (it cannot) starts again rather than draw the wrong ink.
    if runs.count != strokes.count { build(from: strokes); counters.rebuilds += 1 }
  }

  /// A fresh buffer from the page as it is now.
  private func build(from strokes: PageStrokes) {
    let total = strokes.segmentCount
    instanceCount = 0
    deadInstances = 0
    runs.removeAll(keepingCapacity: true)
    window = nil
    windowRange = nil
    windowCount = 0
    allocate(capacity: total + total / 4 + 64, keeping: 0)
    if let buffer = instances {
      let base = buffer.contents().bindMemory(to: SegmentInstance.self, capacity: capacity)
      for stroke in strokes.strokes {
        let n = StrokeInstances.write(stroke, to: base + instanceCount)
        runs.append(Run(start: UInt32(instanceCount), count: UInt32(n)))
        instanceCount += n
      }
    }
    isPristine = true
    isStale = false
    orderValid = false
    epoch = strokes.epoch
    sequence = strokes.journalEnd
  }

  /// Replays one edit; false if it does not fit the mirror (the caller rebuilds).
  private func apply(_ edit: StrokeEdit) -> Bool {
    var floor = 0
    for c in edit.changes {
      guard c.index >= floor, c.index + c.removed.count <= runs.count else { return false }
      floor = c.index + c.removed.count
    }
    var incoming = 0
    for c in edit.changes { for stroke in c.inserted { incoming += stroke.segmentCount } }
    if instances == nil || instanceCount + incoming > capacity {
      allocate(capacity: (instanceCount + incoming) * 3 / 2 + 64, keeping: instanceCount)
    }
    guard let buffer = instances else { return false }
    let base = buffer.contents().bindMemory(to: SegmentInstance.self, capacity: capacity)

    var fresh: [[Run]] = []
    fresh.reserveCapacity(edit.changes.count)
    for c in edit.changes {
      var made: [Run] = []
      made.reserveCapacity(c.inserted.count)
      for stroke in c.inserted {
        let n = StrokeInstances.write(stroke, to: base + instanceCount)
        made.append(Run(start: UInt32(instanceCount), count: UInt32(n)))
        instanceCount += n
      }
      fresh.append(made)
    }
    let tailAppend = edit.changes.count == 1 && edit.changes[0].removed.isEmpty && edit.changes[0].index == runs.count
    for c in edit.changes { for r in runs[c.index..<(c.index + c.removed.count)] { deadInstances += Int(r.count) } }
    if !tailAppend { isPristine = false }
    if orderValid && !orderStart.isEmpty && hidden.isEmpty && !isPristine {
      patchOrder(edit, fresh: fresh)
    } else {
      orderValid = false
    }
    if edit.changes.count <= PageStrokes.inPlaceChangeLimit {
      for (c, made) in zip(edit.changes, fresh).reversed() { runs.replaceSubrange(c.index..<(c.index + c.removed.count), with: made) }
    } else {
      var merged: [Run] = []
      merged.reserveCapacity(runs.count)
      var cursor = 0
      for (c, made) in zip(edit.changes, fresh) {
        merged.append(contentsOf: runs[cursor..<c.index])
        merged.append(contentsOf: made)
        cursor = c.index + c.removed.count
      }
      merged.append(contentsOf: runs[cursor...])
      runs = merged
    }
    window = nil
    windowRange = nil
    counters.editsApplied += 1
    return true
  }

  /// A new buffer with room for `capacity` instances, the first `keeping` copied over. The old one
  /// is released here but lives on in any command buffer still drawing from it.
  private func allocate(capacity newCapacity: Int, keeping: Int) {
    guard let buffer = device.makeBuffer(length: max(newCapacity, 1) * StrokeInstances.stride, options: .storageModeShared) else { return }
    buffer.label = "stroke instances"
    if keeping > 0, let old = instances { memcpy(buffer.contents(), old.contents(), keeping * StrokeInstances.stride) }
    instances = buffer
    capacity = max(newCapacity, 1)
  }

  // MARK: The draw list

  /// Patches `order` and `orderStart` for `edit`, before `runs` changes (they describe the list as it was). In place for a few
  /// changes (each moves the tail of the list once, last change first so the positions of the others still hold); one merging
  /// pass over the list for many.
  private func patchOrder(_ edit: StrokeEdit, fresh: [[Run]]) {
    func length(_ range: Range<Int>) -> Int { runs[range].reduce(0) { $0 + Int($1.count) } }
    func indices(of made: [Run]) -> [UInt32] {
      var out: [UInt32] = []
      out.reserveCapacity(made.reduce(0) { $0 + Int($1.count) })
      for run in made { for k in 0..<run.count { out.append(run.start + k) } }
      return out
    }
    if edit.changes.count <= PageStrokes.inPlaceChangeLimit {
      for (c, made) in zip(edit.changes, fresh).reversed() {
        let end = c.index + c.removed.count
        let p = c.index < runs.count ? orderStart[c.index] : order.count
        let removedLength = length(c.index..<end)
        let incoming = indices(of: made)
        order.replaceSubrange(p..<(p + removedLength), with: incoming)
        var starts: [Int] = []
        starts.reserveCapacity(made.count)
        var at = p
        for run in made { starts.append(at); at += Int(run.count) }
        orderStart.replaceSubrange(c.index..<end, with: starts)
        let delta = incoming.count - removedLength
        if delta != 0 { for i in (c.index + made.count)..<orderStart.count { orderStart[i] += delta } }
        orderElementsPatched += removedLength + incoming.count
      }
    } else {
      var newOrder: [UInt32] = []
      newOrder.reserveCapacity(order.count + edit.insertedCount * 12)
      var newStart: [Int] = []
      newStart.reserveCapacity(runs.count + edit.insertedCount)
      var cursor = 0
      func copyUntouched(through stop: Int) {
        guard cursor < stop else { return }
        let from = orderStart[cursor]
        let to = stop < runs.count ? orderStart[stop] : order.count
        let base = newOrder.count - from
        newOrder.append(contentsOf: order[from..<to])
        for i in cursor..<stop { newStart.append(orderStart[i] + base) }
      }
      for (c, made) in zip(edit.changes, fresh) {
        copyUntouched(through: c.index)
        for run in made {
          newStart.append(newOrder.count)
          for k in 0..<run.count { newOrder.append(run.start + k) }
        }
        orderElementsPatched += length(c.index..<(c.index + c.removed.count)) + made.reduce(0) { $0 + Int($1.count) }
        cursor = c.index + c.removed.count
      }
      copyUntouched(through: runs.count)
      order = newOrder
      orderStart = newStart
    }
    orderUploadNeeded = true
  }

  /// The list from scratch: the runs in z-order, the hidden strokes' skipped.
  private func rebuildOrder(from strokes: PageStrokes) {
    var skip: [Int] = hidden.isEmpty ? [] : hidden.compactMap { strokes.index(of: $0) }.sorted()
    skip.append(Int.max)
    var next = 0
    order.removeAll(keepingCapacity: true)
    order.reserveCapacity(liveInstanceCount)
    orderStart.removeAll(keepingCapacity: true)
    let keepStarts = hidden.isEmpty
    if keepStarts { orderStart.reserveCapacity(runs.count) }
    for (i, run) in runs.enumerated() {
      if i == skip[next] { next += 1; continue }
      if keepStarts { orderStart.append(order.count) }
      for k in 0..<run.count { order.append(run.start + k) }
    }
    orderValid = true
    orderUploadNeeded = true
    orderBuilds += 1
  }

  /// Leaves `ids` out of the draw list (the selection layer draws them), or puts them back (an empty set). The page's own
  /// strokes keep their instances: nothing is written, nothing is moved in the instance buffer.
  /// `revision` (the selection state's count of changes of what is hidden) lets a frame that has nothing new skip the set comparison.
  func setHidden(_ ids: @autoclosure () -> Set<StrokeID>, revision: Int? = nil) {
    if let revision, revision == hiddenSource { return }
    hiddenSource = revision ?? Int.min
    let new = ids()
    guard new != hidden else { return }
    hidden = new
    hiddenRevision += 1
    orderValid = false
    window = nil
    windowRange = nil
  }

  // MARK: Compaction

  /// Whether enough of the buffer is dead to be worth a rewrite (not a few instances, not a small fraction).
  var wantsCompaction: Bool { (deadInstances >= 2048 && deadInstances * 4 >= liveInstanceCount) || deadInstances >= 65_536 }

  /// Rewrites the buffer without the dead instances: the same strokes in the same order, so the same pixels, in a new
  /// MTLBuffer. O(the page's instances): the resources call it only when nothing is moving.
  func compact(from strokes: PageStrokes) {
    build(from: strokes)
    counters.compactions += 1
  }

  // MARK: Drawing

  /// What to draw for this page now: every instance in order (a page never edited, nothing culled), the instances of the
  /// cells in view (zoomed in far enough that it saves work) or the z-order list of an edited page.
  func drawPlan(for strokes: PageStrokes, pageSize: Vec2, visible: Rect) -> DrawPlan {
    update(from: strokes)
    if let list = windowList(for: strokes, pageSize: pageSize, visible: visible) { return DrawPlan(listed: true, indices: list.buffer, count: list.count) }
    if isPristine && hidden.isEmpty { return DrawPlan(listed: false, indices: nil, count: instanceCount) }
    if !orderValid { rebuildOrder(from: strokes) }
    if orderUploadNeeded {
      orderBuffer = orderRing.write(order)
      orderUploadNeeded = false
    }
    return DrawPlan(listed: true, indices: orderBuffer, count: order.count)
  }

  /// The instances (in z-order) of the strokes in the cells covering `visible` (page units), or nil when drawing everything
  /// is as good: the view covers most of the page, or the list would be nearly everything. Rebuilt only when the cell window
  /// or the page changes, so a pan inside a window reuses it.
  private func windowList(for strokes: PageStrokes, pageSize: Vec2, visible: Rect) -> (buffer: MTLBuffer?, count: Int)? {
    let range = strokes.cellRange(for: visible, pageSize: pageSize)
    let cells = strokes.gridCellCount(pageSize: pageSize)
    let columns = SpatialGrid.dimensions(size: pageSize, cellSize: PageStrokes.gridCellSize).columns
    // Most of the page in view, or the whole width of it (at and near the fit, where a page is only cut by the top or bottom
    // of the screen): the list would only save vertex work, which the off-screen test in the vertex stage already makes
    // cheap, while rebuilding it each time the cell window moves cost 0.5-2 ms of CPU per frame during a fling at the fit.
    if range.cellCount * 100 >= cells * 55 || (range.maxX - range.minX + 1) * 2 > columns {
      window = nil
      windowRange = nil
      return nil
    }
    if windowRange == range, windowRevision == strokes.revision, windowPageSize == pageSize, windowHiddenRevision == hiddenRevision { return (window, windowCount) }
    var positions: [Int] = []
    for id in strokes.strokeIDs(in: range, pageSize: pageSize) where !hidden.contains(id) { if let i = strokes.index(of: id) { positions.append(i) } }
    positions.sort()
    var list: [UInt32] = []
    for i in positions {
      let run = runs[i]
      for k in 0..<run.count { list.append(run.start + k) }
    }
    window = windowRing.write(list)
    windowCount = list.count
    windowRange = range
    windowRevision = strokes.revision
    windowPageSize = pageSize
    windowHiddenRevision = hiddenRevision
    return (window, windowCount)
  }

  func discardWindow() {
    window = nil
    windowRange = nil
    windowCount = 0
  }
}
