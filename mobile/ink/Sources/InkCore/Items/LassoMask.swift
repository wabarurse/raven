import Foundation

/// A lasso loop turned into a bitmap, so that "is this point inside" is one lookup however many points the loop has. The loop is
/// closed (the last point joins the first) and filled by the non-zero winding rule: a loop that crosses itself selects the inside
/// of every lobe, and one drawn twice round still selects what is inside (the even-odd rule would call it outside).
///
/// The cells are about `maximumCells` across the loop's own bounds (never smaller than a page unit), so a point is classified by the
/// cell it falls in: at the loop's edge the answer can be wrong by half a cell (1 to 3 page units), which no selection rule that
/// asks for "half of a stroke's length" can notice.
public struct LassoMask {
  public let bounds: Rect
  public let cell: Double
  public let columns: Int
  public let rows: Int
  private var filled: [Bool]

  public static let maximumCells = 256

  /// An empty mask (nothing is inside).
  public static let empty = LassoMask(loop: [])

  /// `loop`: the points of the loop in page units; `clip`: the part of the plane worth looking at (the page, a margin more).
  public init(loop: [Vec2], clip: Rect? = nil) {
    guard loop.count >= 3 else {
      bounds = Rect(origin: .zero, size: .zero)
      cell = 1
      columns = 0
      rows = 0
      filled = []
      return
    }
    var lo = loop[0], hi = loop[0]
    for p in loop { lo = Vec2(min(lo.x, p.x), min(lo.y, p.y)); hi = Vec2(max(hi.x, p.x), max(hi.y, p.y)) }
    if let clip {
      lo = Vec2(max(lo.x, clip.minX), max(lo.y, clip.minY))
      hi = Vec2(min(hi.x, clip.maxX), min(hi.y, clip.maxY))
    }
    guard hi.x > lo.x, hi.y > lo.y else {
      bounds = Rect(origin: lo, size: .zero)
      cell = 1
      columns = 0
      rows = 0
      filled = []
      return
    }
    let size = hi - lo
    let cell = max(max(size.x, size.y) / Double(Self.maximumCells), 1)
    let columns = Int((size.x / cell).rounded(.up)), rows = Int((size.y / cell).rounded(.up))
    self.bounds = Rect(origin: lo, size: size)
    self.cell = cell
    self.columns = columns
    self.rows = rows
    var filled = [Bool](repeating: false, count: columns * rows)

    // Scanline: per row, the crossings of the loop with the row's centre line, signed by direction, left to right.
    var crossings: [(x: Double, direction: Int)] = []
    for row in 0..<rows {
      let y = lo.y + (Double(row) + 0.5) * cell
      crossings.removeAll(keepingCapacity: true)
      var previous = loop[loop.count - 1]
      for p in loop {
        if (previous.y <= y) != (p.y <= y) {
          let x = previous.x + (y - previous.y) / (p.y - previous.y) * (p.x - previous.x)
          crossings.append((x, p.y > previous.y ? 1 : -1))
        }
        previous = p
      }
      crossings.sort { $0.x < $1.x }
      var winding = 0
      for k in 0..<max(crossings.count - 1, 0) {
        winding += crossings[k].direction
        guard winding != 0 else { continue }
        let first = max(Int(((crossings[k].x - lo.x) / cell - 0.5).rounded(.up)), 0)
        let last = min(Int(((crossings[k + 1].x - lo.x) / cell - 0.5).rounded(.down)), columns - 1)
        if first <= last { for column in first...last { filled[row * columns + column] = true } }
      }
    }
    self.filled = filled
  }

  public var isEmpty: Bool { columns == 0 || rows == 0 }

  public func contains(_ p: Vec2) -> Bool {
    let column = Int(((p.x - bounds.minX) / cell).rounded(.down)), row = Int(((p.y - bounds.minY) / cell).rounded(.down))
    guard column >= 0, column < columns, row >= 0, row < rows else { return false }
    return filled[row * columns + column]
  }

  /// The loop's bounds as the mask sees them (clipped).
  public var cellCount: Int { columns * rows }
}
