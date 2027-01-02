import Foundation
import InkCore

/// Where a page is empty: the largest empty rectangles, what the question carries so the agent knows where it may draw.
///
/// The page is cut into cells of a few units; the cells the ink (and a margin round it) touches are marked; then the largest all-empty
/// rectangle is found with the histogram method (one pass over the cells, whatever the number of strokes), taken, marked, and the next is
/// looked for. So the answers do not overlap, and the cost is the marking (one small box per stroke segment) plus a few passes over ~15 000 cells.
public enum FreeSpaceFinder {
  /// The boxes of the ink: one per stroke segment (tighter than a box per stroke: a long diagonal does not fence a whole quarter of the page).
  public static func occupiedRects(of strokes: [Stroke]) -> [Rect] {
    var out: [Rect] = []
    out.reserveCapacity(strokes.count * 4)
    for stroke in strokes {
      for i in 0..<stroke.segmentCount { out.append(stroke.segment(i).bounds) }
    }
    return out
  }

  /// At most `limit` empty rectangles, largest first, each at least `minimumSide` on both sides, at least `margin` from the ink and
  /// `edgeInset` from the page edge. `occupied` is the boxes of strokes and pictures.
  public static func largestEmptyRects(pageSize: Vec2, occupied: [Rect], limit: Int = 5, margin: Double = 8, minimumSide: Double = 48, edgeInset: Double = 12) -> [Rect] {
    guard pageSize.x > 0, pageSize.y > 0, pageSize.x.isFinite, pageSize.y.isFinite, limit > 0 else { return [] }
    let cell = max(max(pageSize.x, pageSize.y) / 140, 3)
    let columns = Int((pageSize.x / cell).rounded(.up)), rows = Int((pageSize.y / cell).rounded(.up))
    guard columns > 0, rows > 0, columns * rows <= 1_000_000 else { return [] }
    var grid = [Bool](repeating: false, count: columns * rows)

    func mark(minX: Double, minY: Double, maxX: Double, maxY: Double) {
      guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return }
      func index(_ v: Double, _ count: Int) -> Int { Int(min(max((v / cell).rounded(.down), -1), Double(count))) }
      let c0 = max(index(minX, columns), 0), c1 = min(index(maxX, columns), columns - 1)
      let r0 = max(index(minY, rows), 0), r1 = min(index(maxY, rows), rows - 1)
      guard c0 <= c1, r0 <= r1 else { return }
      for r in r0...r1 {
        for c in c0...c1 { grid[r * columns + c] = true }
      }
    }

    for r in occupied { mark(minX: r.minX - margin, minY: r.minY - margin, maxX: r.maxX + margin, maxY: r.maxY + margin) }
    mark(minX: -1, minY: -1, maxX: edgeInset, maxY: pageSize.y + 1)
    mark(minX: pageSize.x - edgeInset, minY: -1, maxX: pageSize.x + 1, maxY: pageSize.y + 1)
    mark(minX: -1, minY: -1, maxX: pageSize.x + 1, maxY: edgeInset)
    mark(minX: -1, minY: pageSize.y - edgeInset, maxX: pageSize.x + 1, maxY: pageSize.y + 1)

    let minimumCells = Int((minimumSide / cell).rounded(.up))
    var found: [Rect] = []
    for _ in 0..<limit {
      guard let best = largest(in: grid, columns: columns, rows: rows, minimumCells: minimumCells) else { break }
      for r in best.row..<(best.row + best.height) {
        for c in best.column..<(best.column + best.width) { grid[r * columns + c] = true }
      }
      let x = Double(best.column) * cell, y = Double(best.row) * cell
      found.append(Rect(x: x, y: y, width: min(Double(best.width) * cell, pageSize.x - x), height: min(Double(best.height) * cell, pageSize.y - y)))
    }
    return found
  }

  private struct Cells {
    var column: Int
    var row: Int
    var width: Int
    var height: Int
    var area: Int { width * height }
  }

  private static func largest(in grid: [Bool], columns: Int, rows: Int, minimumCells: Int) -> Cells? {
    var heights = [Int](repeating: 0, count: columns + 1)
    var best: Cells?
    for r in 0..<rows {
      for c in 0..<columns { heights[c] = grid[r * columns + c] ? 0 : heights[c] + 1 }
      var stack: [Int] = []
      for c in 0...columns {
        while let top = stack.last, heights[top] >= heights[c] {
          stack.removeLast()
          let h = heights[top]
          let left = stack.last.map { $0 + 1 } ?? 0
          let w = c - left
          if h >= minimumCells, w >= minimumCells, best.map({ h * w > $0.area }) ?? true {
            best = Cells(column: left, row: r - h + 1, width: w, height: h)
          }
        }
        stack.append(c)
      }
    }
    return best
  }
}
