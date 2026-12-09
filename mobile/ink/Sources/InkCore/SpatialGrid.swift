import Foundation

/// A uniform grid over a page: each cell lists the items (segment numbers) whose bounds touch it.
/// Used now to cull the segments outside the viewport at high zoom, and later to find the strokes
/// under a Pencil (eraser) or inside a lasso without visiting thousands of them.
///
/// Items outside the page land in the border cells (cell coordinates clamp), so a stroke that
/// strays past the page edge is still found and a query never misses it.
public struct SpatialGrid {
  public let size: Vec2
  public let cellSize: Double
  public let columns: Int
  public let rows: Int
  private var cells: [[UInt32]]

  /// A cell range, inclusive: the unit queries and culling windows are expressed in.
  public struct CellRange: Equatable {
    public var minX: Int, minY: Int, maxX: Int, maxY: Int
    public init(minX: Int, minY: Int, maxX: Int, maxY: Int) {
      self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    public var cellCount: Int { (maxX - minX + 1) * (maxY - minY + 1) }
  }

  public init(size: Vec2, cellSize: Double = 32) {
    self.size = size
    self.cellSize = cellSize
    (columns, rows) = Self.dimensions(size: size, cellSize: cellSize)
    cells = Array(repeating: [], count: columns * rows)
  }

  public var totalCells: Int { columns * rows }

  /// Columns and rows of a grid over `size`: geometry only, so a caller can ask which cells a
  /// rectangle covers without building (or owning) the items.
  public static func dimensions(size: Vec2, cellSize: Double) -> (columns: Int, rows: Int) {
    (max(Int((size.x / cellSize).rounded(.up)), 1), max(Int((size.y / cellSize).rounded(.up)), 1))
  }

  /// The cells a rectangle touches in a grid over `size`.
  public static func cellRange(for rect: Rect, size: Vec2, cellSize: Double) -> CellRange {
    let (columns, rows) = dimensions(size: size, cellSize: cellSize)
    func clamp(_ v: Double, _ n: Int) -> Int { min(max(Int((v / cellSize).rounded(.down)), 0), n - 1) }
    return CellRange(minX: clamp(rect.minX, columns), minY: clamp(rect.minY, rows), maxX: clamp(rect.maxX, columns), maxY: clamp(rect.maxY, rows))
  }

  /// The cells a rectangle touches.
  public func cellRange(for rect: Rect) -> CellRange { Self.cellRange(for: rect, size: size, cellSize: cellSize) }

  public mutating func insert(_ item: UInt32, bounds: Rect) {
    let r = cellRange(for: bounds)
    for y in r.minY...r.maxY {
      for x in r.minX...r.maxX { cells[y * columns + x].append(item) }
    }
  }

  /// Like `insert`, for an item whose bounds are inserted in pieces (a stroke's segments, one after another):
  /// a cell that already ends with the item is not given it twice. Only correct when nothing else was inserted in between.
  public mutating func insertConsecutive(_ item: UInt32, bounds: Rect) {
    let r = cellRange(for: bounds)
    for y in r.minY...r.maxY {
      for x in r.minX...r.maxX where cells[y * columns + x].last != item { cells[y * columns + x].append(item) }
    }
  }

  /// Takes `item` out of the cells that `bounds` covers (the same bounds it was inserted with). A cell that does not
  /// have it (the item's other pieces were removed first) is left alone.
  public mutating func remove(_ item: UInt32, bounds: Rect) {
    let r = cellRange(for: bounds)
    for y in r.minY...r.maxY {
      for x in r.minX...r.maxX {
        if let i = cells[y * columns + x].lastIndex(of: item) { cells[y * columns + x].remove(at: i) }
      }
    }
  }

  public mutating func removeAll() {
    for i in cells.indices { cells[i].removeAll(keepingCapacity: true) }
  }

  /// Every item in the cells of `range`, each once, ascending. Cell-aligned, so a little more than
  /// the exact rectangle: a superset, never a subset.
  public func items(in range: CellRange) -> [UInt32] {
    var out: [UInt32] = []
    for y in range.minY...range.maxY {
      for x in range.minX...range.maxX { out.append(contentsOf: cells[y * columns + x]) }
    }
    out.sort()
    var unique: [UInt32] = []
    unique.reserveCapacity(out.count)
    var last: UInt32?
    for item in out where item != last {
      unique.append(item)
      last = item
    }
    return unique
  }

  public func items(in rect: Rect) -> [UInt32] { items(in: cellRange(for: rect)) }

  /// Entries stored (an item in several cells counts in each): the index's memory, roughly 4 bytes each.
  public var entryCount: Int { cells.reduce(0) { $0 + $1.count } }
}
