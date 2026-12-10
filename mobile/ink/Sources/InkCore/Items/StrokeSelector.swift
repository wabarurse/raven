import Foundation
import simd

/// Which strokes of a page a lasso loop or a tap picks, over the page's spatial grid.
///
/// **The rule.** A stroke is selected when at least half of its length lies inside the loop (`selectedShare`). Length is the length of
/// the centre line (each segment's length is that of its control polygon's average with its chord, which is within a few
/// percent of the arc), and a segment is inside or outside by the middle of it (long segments by several points of it): a segment
/// that straddles the loop's edge is counted whole on one side, which moves the share by at most one segment's length and so
/// never matters against "half". A dot is inside when its centre is. A stroke that is shorter than nothing (every node on one point)
/// is judged by that point.
///
/// **Cost.** One bitmap lookup per segment, no loop edge is visited per point. Strokes come from the grid when the loop covers less
/// than a quarter of the page's cells, else the whole list is walked (a loop round a page costs the same as the grid's candidate
/// list would, without sorting it). 10 000 strokes: about a millisecond on a Mac.
public enum StrokeSelector {
  public static let selectedShare = 0.5

  /// The part of `stroke`'s length that lies inside `mask`, 0...1.
  public static func insideShare(of stroke: Stroke, in mask: LassoMask) -> Double {
    let nodes = stroke.nodes
    guard !nodes.isEmpty else { return 0 }
    if nodes.count == 1 { return mask.contains(nodes[0].point) ? 1 : 0 }
    var total = 0.0, inside = 0.0
    var i = 0
    while i + 2 < nodes.count {
      let a = nodes[i].point, b = nodes[i + 1].point, c = nodes[i + 2].point
      let length = (simd_length(c - a) + simd_length(b - a) + simd_length(c - b)) / 2
      let pieces = min(max(Int(length / (2 * mask.cell)), 1), 4)
      for k in 0..<pieces {
        let t = (Double(k) + 0.5) / Double(pieces)
        let u = 1 - t
        let p = a * (u * u) + b * (2 * u * t) + c * (t * t)
        total += length / Double(pieces)
        if mask.contains(p) { inside += length / Double(pieces) }
      }
      i += 2
    }
    guard total > 0 else { return mask.contains(nodes[0].point) ? 1 : 0 }
    return inside / total
  }

  /// The strokes of `page` the loop selects, in z-order (bottom first).
  public static func strokes(in page: PageStrokes, pageSize: Vec2, mask: LassoMask) -> [Stroke] {
    guard !mask.isEmpty, page.count > 0 else { return [] }
    let box = mask.bounds
    func test(_ stroke: Stroke) -> Bool {
      // The bounds of the nodes first: a stroke whose nodes lie wholly outside the loop's box has nothing inside it.
      var minX = Float.infinity, maxX = -Float.infinity, minY = Float.infinity, maxY = -Float.infinity
      for n in stroke.nodes { minX = min(minX, n.x); maxX = max(maxX, n.x); minY = min(minY, n.y); maxY = max(maxY, n.y) }
      if Double(maxX) < box.minX || Double(minX) > box.maxX || Double(maxY) < box.minY || Double(minY) > box.maxY { return false }
      return insideShare(of: stroke, in: mask) >= selectedShare
    }
    let range = page.cellRange(for: box, pageSize: pageSize)
    if range.cellCount * 4 >= page.gridCellCount(pageSize: pageSize) {
      return page.strokes.filter(test)
    }
    var positions: [Int] = []
    for id in page.strokeIDs(in: range, pageSize: pageSize) { if let i = page.index(of: id) { positions.append(i) } }
    positions.sort()
    return positions.map { page.strokes[$0] }.filter(test)
  }

  /// The topmost stroke whose ink a disc of radius `reach` at `point` touches, if any (a tap).
  public static func stroke(at point: Vec2, reach: Double, in page: PageStrokes, pageSize: Vec2) -> Stroke? {
    guard page.count > 0 else { return nil }
    let probe = Rect(x: point.x - reach, y: point.y - reach, width: 2 * reach, height: 2 * reach)
    var best: (index: Int, stroke: Stroke)?
    for id in page.strokeIDs(near: probe, pageSize: pageSize) {
      guard let i = page.index(of: id), best == nil || i > best!.index else { continue }
      let stroke = page.strokes[i]
      if StrokeGeometry.touches(stroke, disc: point, reach: reach) { best = (i, stroke) }
    }
    return best?.stroke
  }
}
