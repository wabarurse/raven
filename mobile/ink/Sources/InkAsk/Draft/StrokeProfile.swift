import Foundation
import InkCore

/// A stroke with the length of each of its segments, so the first part of it (by length) can be cut off: what a pen has drawn of it so far.
struct StrokeProfile {
  let stroke: Stroke
  let segmentLengths: [Double]
  let total: Double

  init(_ stroke: Stroke) {
    self.stroke = stroke
    if stroke.isDot {
      segmentLengths = []
      total = 0
    } else {
      segmentLengths = (0..<stroke.segmentCount).map { StrokeProfile.length(of: stroke.segment($0)) }
      total = segmentLengths.reduce(0, +)
    }
  }

  private static func length(of segment: QuadraticSegment) -> Double {
    var length = 0.0
    var last = segment.a.point
    for i in 1...8 {
      let p = segment.point(at: Double(i) / 8)
      length += (p - last).length
      last = p
    }
    return length
  }

  /// The stroke as far as `length` of it has been drawn: the same stroke up to there, cut inside a segment where that falls (the segment is
  /// split, radius included). Nothing drawn yet is a dot at the start (the pen has touched down); all of it is the stroke itself.
  func prefix(length: Double) -> Stroke {
    guard !stroke.isDot, length < total else { return stroke }
    guard length > 0 else { return Stroke(id: stroke.id, color: stroke.color, nodes: [stroke.nodes[0]], group: stroke.group) }
    var before = 0.0
    for (i, segmentLength) in segmentLengths.enumerated() {
      guard length <= before + segmentLength || i == segmentLengths.count - 1 else {
        before += segmentLength
        continue
      }
      let t = Float(segmentLength > 0 ? min(max((length - before) / segmentLength, 0), 1) : 1)
      let a = stroke.nodes[2 * i], b = stroke.nodes[2 * i + 1], c = stroke.nodes[2 * i + 2]
      let ab = StrokeNode.mix(a, b, t), bc = StrokeNode.mix(b, c, t)
      let end = StrokeNode.mix(ab, bc, t)
      return Stroke(id: stroke.id, color: stroke.color, nodes: Array(stroke.nodes[0...(2 * i)]) + [ab, end], group: stroke.group)
    }
    return stroke
  }
}
