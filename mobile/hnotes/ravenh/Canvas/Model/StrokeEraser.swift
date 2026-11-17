import CoreGraphics
import PencilKit

/// ravenh's own eraser, used only when the eraser has a filter (highlighter
/// only / pen only — PencilKit's `PKEraserTool` cannot filter). Incremental,
/// so a sweep costs per stroke touched, never per stroke on the page:
///  - the page's strokes are read ONCE when the sweep begins (`init`) and
///    bucketed by their render bounds into a coarse grid;
///  - each move tests only the grid cells the eraser's SEGMENT (previous →
///    current tip, widened by the radius) passes over, so a fast sweep
///    cannot jump over a thin stroke between two samples;
///  - `.stroke` removes a hit stroke, `.partial` cuts the points under the
///    tip out and keeps the runs either side as new strokes (same ink,
///    transform and creation date).
/// The page applies `strokes` to PencilKit at most once per rendered frame
/// (`HnotePageView`), not per touch event. Coordinates: the canvas's display
/// coordinates (`PKStroke.transform` applied).
final class StrokeEraser {
  let mode: EraserMode
  let filter: EraserFilter
  /// Tip radius in display points.
  let radius: CGFloat
  /// The live stroke list; nil = erased.
  private(set) var slots: [PKStroke?]
  private var bounds: [CGRect]
  private var grid: [Cell: [Int]] = [:]
  private(set) var erasedCount = 0
  private(set) var changed = false
  static let cellSize: CGFloat = 96

  private struct Cell: Hashable { let x: Int; let y: Int }

  init(strokes: [PKStroke], mode: EraserMode, filter: EraserFilter, radius: CGFloat) {
    self.mode = mode
    self.filter = filter
    self.radius = radius
    slots = strokes
    bounds = []
    bounds.reserveCapacity(strokes.count)
    for (index, stroke) in strokes.enumerated() {
      let box = stroke.renderBounds
      bounds.append(box)
      // Strokes the filter protects are never candidates: not even indexed.
      if filter.erases(stroke.ink.inkType) { insert(index, box) }
    }
  }

  var strokes: [PKStroke] { slots.compactMap { $0 } }

  private func cells(_ rect: CGRect) -> [Cell] {
    guard !rect.isNull, !rect.isInfinite else { return [] }
    let s = Self.cellSize
    let x0 = Int(floor(rect.minX / s)), x1 = Int(floor(rect.maxX / s))
    let y0 = Int(floor(rect.minY / s)), y1 = Int(floor(rect.maxY / s))
    guard (x1 - x0 + 1) * (y1 - y0 + 1) < 4096 else { return [] }
    var out: [Cell] = []
    for x in x0...x1 { for y in y0...y1 { out.append(Cell(x: x, y: y)) } }
    return out
  }

  private func insert(_ index: Int, _ box: CGRect) {
    for cell in cells(box) { grid[cell, default: []].append(index) }
  }

  /// Erases along the tip's path from `a` to `b`. True when anything changed.
  @discardableResult
  func erase(from a: CGPoint, to b: CGPoint) -> Bool {
    let reach = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
      .insetBy(dx: -radius, dy: -radius)
    var seen = Set<Int>()
    var did = false
    for cell in cells(reach) {
      for index in grid[cell] ?? [] where seen.insert(index).inserted {
        guard let stroke = slots[index], bounds[index].intersects(reach) else { continue }
        switch mode {
        case .stroke:
          if Self.hits(stroke, a, b, radius) { slots[index] = nil; erasedCount += 1; did = true }
        case .partial:
          guard let pieces = Self.cut(stroke, a, b, radius) else { continue }
          slots[index] = nil
          erasedCount += 1
          did = true
          for piece in pieces {
            slots.append(piece)
            let box = piece.renderBounds
            bounds.append(box)
            insert(slots.count - 1, box)
          }
        }
      }
    }
    if did { changed = true }
    return did
  }

  // MARK: Geometry

  static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len = dx * dx + dy * dy
    let t = len > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0
    return hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
  }

  static func segmentsIntersect(_ p1: CGPoint, _ p2: CGPoint, _ q1: CGPoint, _ q2: CGPoint) -> Bool {
    func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
    let d1 = cross(q1, q2, p1), d2 = cross(q1, q2, p2), d3 = cross(p1, p2, q1), d4 = cross(p1, p2, q2)
    return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
  }

  /// Closest distance between segments p1p2 and q1q2.
  static func distance(_ p1: CGPoint, _ p2: CGPoint, _ q1: CGPoint, _ q2: CGPoint) -> CGFloat {
    if segmentsIntersect(p1, p2, q1, q2) { return 0 }
    return min(distance(p1, q1, q2), distance(p2, q1, q2), distance(q1, p1, p2), distance(q2, p1, p2))
  }

  /// The stroke's points in display coordinates, with each point's half ink width.
  static func displayPoints(_ stroke: PKStroke) -> [(CGPoint, CGFloat)] {
    let t = stroke.transform
    let scale = sqrt(abs(t.a * t.d - t.b * t.c))
    return stroke.path.map { ($0.location.applying(t), max($0.size.width, $0.size.height) * scale / 2) }
  }

  static func hits(_ stroke: PKStroke, _ a: CGPoint, _ b: CGPoint, _ radius: CGFloat) -> Bool {
    let points = displayPoints(stroke)
    guard let first = points.first else { return false }
    if points.count == 1 { return distance(first.0, a, b) <= radius + first.1 }
    for (p, q) in zip(points, points.dropFirst()) where distance(p.0, q.0, a, b) <= radius + max(p.1, q.1) {
      return true
    }
    return false
  }

  /// The runs of `stroke` left after cutting out what the tip covered, or nil
  /// when the tip touched nothing. Runs of fewer than two points vanish.
  static func cut(_ stroke: PKStroke, _ a: CGPoint, _ b: CGPoint, _ radius: CGFloat) -> [PKStroke]? {
    let controls = Array(stroke.path)
    let points = displayPoints(stroke)
    guard !points.isEmpty else { return nil }
    let erased = points.map { distance($0.0, a, b) <= radius + $0.1 }
    // A segment the tip crosses between two kept points also splits the run there.
    var cutAfter = [Bool](repeating: false, count: points.count)
    for i in 0..<(points.count - 1) where !erased[i] && !erased[i + 1] {
      if distance(points[i].0, points[i + 1].0, a, b) <= radius + max(points[i].1, points[i + 1].1) { cutAfter[i] = true }
    }
    guard erased.contains(true) || cutAfter.contains(true) else { return nil }
    var runs: [[PKStrokePoint]] = []
    var run: [PKStrokePoint] = []
    for i in controls.indices {
      if erased[i] {
        if run.count >= 2 { runs.append(run) }
        run = []
        continue
      }
      run.append(controls[i])
      if cutAfter[i] { if run.count >= 2 { runs.append(run) }; run = [] }
    }
    if run.count >= 2 { runs.append(run) }
    return runs.map { pts in
      PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: pts, creationDate: stroke.path.creationDate),
               transform: stroke.transform, mask: nil)
    }
  }
}
