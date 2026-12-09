import Foundation
import Metal
import InkCore

/// The GPU copy of the stroke being drawn: the same 44-byte instances as a committed stroke, in a
/// small buffer of its own that is rewritten for every frame.
///
/// Why not the page's buffer. The page's buffer is append-only (a frame in flight may be reading
/// it), and its last instance carries the "last segment" flag, so extending a stroke there would
/// leave the old end flagged and draw its end circle again at every extension. The live stroke also
/// has a provisional tail (the fit of the newest samples and the predicted touches) that is replaced
/// on every update, which an append-only buffer cannot do.
///
/// Why a ring. A rewrite must never land in bytes a frame in flight is reading: each frame writes the
/// next buffer of a ring of `slots`, which is more than the frames a layer can have in flight
/// (`CAMetalLayer.maximumDrawableCount` is at most 3), and `nextDrawable` blocks before a fourth
/// frame could start, so the buffer being written was last read at least `slots - 3` frames ago.
final class LiveStrokeBuffer {
  static let slots = 4

  private let device: MTLDevice
  private var ring: [MTLBuffer?] = Array(repeating: nil, count: LiveStrokeBuffer.slots)
  private var next = 0
  private(set) var instanceCount = 0

  init(device: MTLDevice) { self.device = device }

  /// Writes the live stroke's instances into the next buffer of the ring and returns it, or nil
  /// when the stroke has nothing to draw.
  func write(_ live: LiveStroke) -> MTLBuffer? {
    let stroke = live.stroke
    let count = StrokeInstances.count(of: stroke)
    instanceCount = 0
    guard count > 0 else { return nil }
    let slot = next
    next = (next + 1) % Self.slots
    let needed = count * StrokeInstances.stride
    if ring[slot] == nil || ring[slot]!.length < needed {
      // Room to grow, so a stroke that is being extended does not allocate on every frame.
      let capacity = max(needed * 2, 64 * StrokeInstances.stride)
      guard let made = device.makeBuffer(length: capacity, options: .storageModeShared) else { return nil }
      made.label = "live stroke \(slot)"
      ring[slot] = made
    }
    guard let buffer = ring[slot] else { return nil }
    let base = buffer.contents().bindMemory(to: SegmentInstance.self, capacity: count)
    instanceCount = StrokeInstances.write(stroke, token: SegmentInstance.liveToken, to: base)
    return buffer
  }

  var gpuBytes: Int { ring.reduce(0) { $0 + ($1?.length ?? 0) } }
}
