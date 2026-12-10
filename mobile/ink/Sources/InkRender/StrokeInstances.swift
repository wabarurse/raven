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
  /// The stroke's token lives in the bits above the two flags. The fragment shader keeps, per pixel, the
  /// token of the stroke that last drew there and the largest coverage that stroke has written, so the
  /// segments of one stroke are composited as their exact union (see `ShaderSource.strokeBody`).
  static let tokenShift: UInt32 = 2
  static let tokenBits: UInt32 = 20
  /// The live stroke's token: no committed stroke has it.
  static let liveToken: UInt32 = (1 << tokenBits) - 1

  /// A committed stroke's token from its id: nonzero, never the live token, and different for strokes whose ids differ by
  /// less than a million (two strokes can only share a token if exactly that many ids were issued between them). It
  /// does not depend on where the stroke is in the page, so a stroke cut into pieces, or put back by an undo, keeps
  /// drawing with the token its instances were written with.
  static func token(for id: StrokeID) -> UInt32 { UInt32(id.raw % UInt64(liveToken - 1)) + 1 }
}

enum StrokeInstances {
  static let stride = MemoryLayout<SegmentInstance>.stride

  /// Instances of `stroke` (a dot is one; a chain has one per complete segment).
  static func count(of stroke: Stroke) -> Int { stroke.segmentCount }

  static func instance(_ stroke: Stroke, segment i: Int, token: UInt32) -> SegmentInstance {
    let seg = stroke.segment(i)
    var flags: UInt32 = 0
    if i == stroke.segmentCount - 1 { flags |= SegmentInstance.isLast }
    if stroke.isDot { flags |= SegmentInstance.isDot }
    flags |= token << SegmentInstance.tokenShift
    return SegmentInstance(
      ax: seg.a.x, ay: seg.a.y, ar: max(seg.a.r, 0),
      bx: seg.b.x, by: seg.b.y, br: max(seg.b.r, 0),
      cx: seg.c.x, cy: seg.c.y, cr: max(seg.c.r, 0),
      color: stroke.color.packed, flags: flags)
  }

  /// Writes every segment of one stroke (the live stroke's buffer); returns how many.
  @discardableResult
  static func write(_ stroke: Stroke, token: UInt32, to out: UnsafeMutablePointer<SegmentInstance>) -> Int {
    let n = stroke.segmentCount
    for i in 0..<n { (out + i).initialize(to: instance(stroke, segment: i, token: token)) }
    return n
  }

  /// Writes every segment of one committed stroke (its token from its group: the id of the stroke it was cut from, or its own); returns how many.
  @discardableResult
  static func write(_ stroke: Stroke, to out: UnsafeMutablePointer<SegmentInstance>) -> Int {
    write(stroke, token: SegmentInstance.token(for: stroke.group), to: out)
  }
}
