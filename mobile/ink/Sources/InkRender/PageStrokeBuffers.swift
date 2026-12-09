import Foundation
import Metal
import InkCore

/// The GPU side of one page's strokes: an instance buffer (one 44-byte record per segment, in
/// drawing order) built once and then only appended to, and, at high zoom, an index buffer that
/// lists the segments of the grid cells in view.
///
/// Why this cannot disagree with the page during a movement. Nothing here depends on the camera
/// except the optional index list, and that is a pure culling aid: it only drops segments whose
/// cells are outside the viewport, so the pixels are identical to drawing everything. The camera
/// reaches the stroke only through the page uniforms, the very ones the paper is drawn with.
///
/// Why a draw never races a write. A buffer the GPU may still be reading is never overwritten:
/// appends write past the instances every earlier frame used, and a rebuild or a new index list is
/// a new MTLBuffer (the old one stays alive in the command buffers that use it).
final class PageStrokeBuffers {
  private let device: MTLDevice
  private(set) var instances: MTLBuffer?
  private(set) var instanceCount = 0
  private var capacity = 0
  /// Set when something other than a tail append changed the page: rebuild before the next draw.
  var isStale = true
  private var builtRevision: UInt64 = 0

  private(set) var index: MTLBuffer?
  private(set) var indexCount = 0
  private var indexRange: SpatialGrid.CellRange?
  private var indexRevision: UInt64 = 0
  private var indexPageSize = Vec2.zero

  /// The frame this page was last drawn in (for evicting the least recently used).
  var lastUsedFrame: UInt64 = 0

  init(device: MTLDevice) { self.device = device }

  var gpuBytes: Int { (instances?.length ?? 0) + (index?.length ?? 0) }

  /// Brings the instance buffer up to date with the page; true if anything was written.
  @discardableResult
  func update(from strokes: PageStrokes) -> Bool {
    if !isStale && builtRevision == strokes.revision && instances != nil { return false }
    let total = strokes.segmentCount
    if isStale || instances == nil || total < instanceCount {
      rebuild(from: strokes)
    } else if total > instanceCount {
      append(from: strokes, total: total)
    }
    builtRevision = strokes.revision
    isStale = false
    return true
  }

  private func rebuild(from strokes: PageStrokes) {
    let total = strokes.segmentCount
    instances = nil
    capacity = 0
    instanceCount = 0
    index = nil
    indexRange = nil
    guard total > 0 else { return }
    allocate(capacity: total + total / 4 + 64, keeping: 0)
    if let buffer = instances {
      let base = buffer.contents().bindMemory(to: SegmentInstance.self, capacity: capacity)
      instanceCount = StrokeInstances.write(strokes, from: 0, to: base)
    }
  }

  private func append(from strokes: PageStrokes, total: Int) {
    if total > capacity { allocate(capacity: total * 3 / 2 + 64, keeping: instanceCount) }
    guard let buffer = instances else { return }
    let base = buffer.contents().bindMemory(to: SegmentInstance.self, capacity: capacity)
    instanceCount += StrokeInstances.write(strokes, from: instanceCount, to: base + instanceCount)
  }

  /// A new buffer with room for `capacity` instances, the first `keeping` copied over. The old one
  /// is released here but lives on in any command buffer still drawing from it.
  private func allocate(capacity newCapacity: Int, keeping: Int) {
    guard let buffer = device.makeBuffer(length: newCapacity * StrokeInstances.stride, options: .storageModeShared) else { return }
    buffer.label = "stroke instances"
    if keeping > 0, let old = instances { memcpy(buffer.contents(), old.contents(), keeping * StrokeInstances.stride) }
    instances = buffer
    capacity = newCapacity
  }

  /// The segment list for the cells covering `visible` (page units), or nil when drawing every
  /// segment is as good: the view covers most of the page, or the list would be nearly everything.
  /// Rebuilt only when the cell window or the page changes, so a pan inside a window reuses it.
  func window(for strokes: PageStrokes, pageSize: Vec2, visible: Rect) -> Bool {
    let range = strokes.cellRange(for: visible, pageSize: pageSize)
    let cells = strokes.gridCellCount(pageSize: pageSize)
    let columns = SpatialGrid.dimensions(size: pageSize, cellSize: PageStrokes.gridCellSize).columns
    // Most of the page in view, or the whole width of it (at and near the fit, where a page is
    // only cut by the top or bottom of the screen): the list would only save vertex work, which the
    // off-screen test in the vertex stage already makes cheap, while rebuilding it each time the
    // cell window moves cost 0.5-2 ms of CPU per frame during a fling at the fit (simulator).
    if range.cellCount * 100 >= cells * 55 || (range.maxX - range.minX + 1) * 2 > columns { index = nil; indexRange = nil; return false }
    if index != nil, indexRange == range, indexRevision == strokes.revision, indexPageSize == pageSize { return true }
    let list = strokes.segments(in: range, pageSize: pageSize).filter { Int($0) < instanceCount }
    guard !list.isEmpty else {
      index = nil
      indexRange = range
      indexCount = 0
      indexRevision = strokes.revision
      indexPageSize = pageSize
      return true
    }
    index = list.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    index?.label = "stroke window"
    indexCount = list.count
    indexRange = range
    indexRevision = strokes.revision
    indexPageSize = pageSize
    return true
  }

  func discardWindow() {
    index = nil
    indexRange = nil
    indexCount = 0
  }
}
