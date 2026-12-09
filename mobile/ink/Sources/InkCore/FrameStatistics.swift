import Foundation

/// What the HUD and the test readout show about rendering.
public struct FrameSnapshot: Equatable {
  /// Frames presented in the last second (0 while idle: nothing draws then, on purpose).
  public var fps: Double
  /// Longest gap between two consecutive frames of a run, last second, ms.
  public var worstIntervalMs: Double
  /// Longest CPU time spent producing one frame (physics + encode + present), last second, ms.
  public var worstWorkMs: Double
  /// Frames that missed their slot since the last reset (an interval of n slots counts n - 1).
  public var dropped: Int
  /// Frames since the last reset.
  public var frames: Int
  /// Longest interval / work time since the last reset, ms (what a test asserts on).
  public var maxIntervalMs: Double
  public var maxWorkMs: Double
}

/// Frame pacing, measured. A "run" is a stretch of consecutive frames: the first frame after an
/// idle gap has no interval (an on-demand renderer is allowed to sleep).
public struct FrameStatistics {
  /// One display slot, seconds (1/120 on ProMotion, 1/60 elsewhere).
  public var slot: TimeInterval
  private var recent: [(t: TimeInterval, interval: Double, work: Double)] = []
  private var lastTimestamp: TimeInterval?
  private var dropped = 0
  private var frames = 0
  private var maxInterval = 0.0
  private var maxWork = 0.0

  public init(slot: TimeInterval = 1.0 / 60) { self.slot = slot }

  /// One frame was presented at `timestamp` (display-link time) and cost `work` seconds of CPU.
  public mutating func record(timestamp: TimeInterval, work: TimeInterval) {
    var interval = 0.0
    if let last = lastTimestamp {
      interval = max(timestamp - last, 0)
      // 1.5 slots of slack: a frame that lands a little late is not a drop.
      if interval > slot * 1.5 { dropped += max(Int((interval / slot).rounded()) - 1, 0) }
      maxInterval = max(maxInterval, interval)
    }
    lastTimestamp = timestamp
    frames += 1
    maxWork = max(maxWork, work)
    recent.append((timestamp, interval, work))
    recent.removeAll { timestamp - $0.t > 1 }
  }

  /// The renderer went to sleep: the next frame starts a new run.
  public mutating func idle() { lastTimestamp = nil }

  public mutating func reset() {
    recent.removeAll()
    lastTimestamp = nil
    dropped = 0
    frames = 0
    maxInterval = 0
    maxWork = 0
  }

  /// `now` is the same clock as the frame timestamps; frames older than a second fall out.
  public func snapshot(now: TimeInterval) -> FrameSnapshot {
    let live = recent.filter { now - $0.t <= 1 }
    return FrameSnapshot(
      fps: Double(live.count),
      worstIntervalMs: (live.map { $0.interval }.max() ?? 0) * 1000,
      worstWorkMs: (live.map { $0.work }.max() ?? 0) * 1000,
      dropped: dropped,
      frames: frames,
      maxIntervalMs: maxInterval * 1000,
      maxWorkMs: maxWork * 1000)
  }
}
