import Foundation
import InkCore

/// One quadratic segment as the GPU reads it: three nodes (x, y, radius), a packed colour and flags.
/// 44 bytes with no padding; mirrors `SegmentInstance` in `ShaderSource+Strokes.swift` field for field.
struct SegmentInstance: Equatable {
  var ax: Float, ay: Float, ar: Float
  var bx: Float, by: Float, br: Float
  var cx: Float, cy: Float, cr: Float
  var color: UInt32
  var flags: UInt32

  static let isLast: UInt32 = 1
  static let isDot: UInt32 = 2
}

enum StrokeInstances {
  static let stride = MemoryLayout<SegmentInstance>.stride

  /// Instances of `stroke` (a dot is one; a chain has one per complete segment).
  static func count(of stroke: Stroke) -> Int { stroke.segmentCount }

  static func instance(_ stroke: Stroke, segment i: Int) -> SegmentInstance {
    let seg = stroke.segment(i)
    var flags: UInt32 = 0
    if i == stroke.segmentCount - 1 { flags |= SegmentInstance.isLast }
    if stroke.isDot { flags |= SegmentInstance.isDot }
    return SegmentInstance(
      ax: seg.a.x, ay: seg.a.y, ar: max(seg.a.r, 0),
      bx: seg.b.x, by: seg.b.y, br: max(seg.b.r, 0),
      cx: seg.c.x, cy: seg.c.y, cr: max(seg.c.r, 0),
      color: stroke.color.packed, flags: flags)
  }

  /// Writes every segment of one stroke (the live stroke's buffer); returns how many.
  @discardableResult
  static func write(_ stroke: Stroke, to out: UnsafeMutablePointer<SegmentInstance>) -> Int {
    let n = stroke.segmentCount
    for i in 0..<n { (out + i).initialize(to: instance(stroke, segment: i)) }
    return n
  }

  /// Writes the page's segments from page-wide segment number `first` to the end at `out`
  /// (which must have room for `strokes.segmentCount - first` instances); returns how many were written.
  @discardableResult
  static func write(_ strokes: PageStrokes, from first: Int, to out: UnsafeMutablePointer<SegmentInstance>) -> Int {
    let total = strokes.segmentCount
    guard first < total, let start = strokes.locate(segment: first) else { return 0 }
    var written = 0
    var strokeIndex = start.stroke
    var segment = start.segment
    let all = strokes.strokes
    while strokeIndex < all.count {
      let stroke = all[strokeIndex]
      let n = stroke.segmentCount
      while segment < n {
        (out + written).initialize(to: instance(stroke, segment: segment))
        written += 1
        segment += 1
      }
      strokeIndex += 1
      segment = 0
    }
    return written
  }
}
