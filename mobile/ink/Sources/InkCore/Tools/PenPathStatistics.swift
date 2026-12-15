import Foundation

/// The numbers of the pen path for the HUD and the test readout.
public struct PenPathSnapshot: Equatable {
  /// From the newest sample a frame drew to that frame's presentation, ms: the last, and the mean of the recent ones.
  public var lastTouchToPresentMs: Double
  public var meanTouchToPresentMs: Double
  public var worstTouchToPresentMs: Double
  /// Samples (coalesced) consumed per frame that consumed any, mean of the recent frames.
  public var samplesPerFrame: Double
  /// Predicted samples drawn in the last frame that had a stroke in progress.
  public var predicted: Int
  /// CPU per frame on the pen path (consuming samples, the builder, the store), ms: mean of recent frames and the worst since reset.
  public var cpuMs: Double
  public var worstCpuMs: Double
  public var frames: Int

  public static let empty = PenPathSnapshot(
    lastTouchToPresentMs: 0, meanTouchToPresentMs: 0, worstTouchToPresentMs: 0, samplesPerFrame: 0, predicted: 0, cpuMs: 0, worstCpuMs: 0, frames: 0)
}

/// Rolling statistics of the pen path. Main thread only (the presentation callback hops there first).
public final class PenPathStatistics {
  private struct Frame {
    var cpu: Double
    var samples: Int
    var predicted: Int
  }

  private let window: Int
  private var frames: [Frame] = []
  private var latencies: [Double] = []
  private var worstCpu = 0.0
  private var worstLatency = 0.0
  private var total = 0
  private var lastLatency = 0.0
  private var lastPredicted = 0

  public init(window: Int = 120) { self.window = max(window, 1) }

  /// A frame that consumed `samples` samples (and drew `predicted` predicted ones) cost `cpu` seconds on the pen path.
  public func recordFrame(cpu: TimeInterval, samples: Int, predicted: Int) {
    frames.append(Frame(cpu: cpu, samples: samples, predicted: predicted))
    if frames.count > window { frames.removeFirst(frames.count - window) }
    worstCpu = max(worstCpu, cpu)
    total += 1
    lastPredicted = predicted
  }

  /// A frame that drew a sample from time `touch` was presented at `presented` (the same clock).
  public func recordPresented(touch: TimeInterval, presented: TimeInterval) {
    let ms = max(presented - touch, 0) * 1000
    latencies.append(ms)
    if latencies.count > window { latencies.removeFirst(latencies.count - window) }
    lastLatency = ms
    worstLatency = max(worstLatency, ms)
  }

  public func reset() {
    frames.removeAll()
    latencies.removeAll()
    worstCpu = 0
    worstLatency = 0
    total = 0
    lastLatency = 0
    lastPredicted = 0
  }

  public var snapshot: PenPathSnapshot {
    let busy = frames.filter { $0.samples > 0 }
    return PenPathSnapshot(
      lastTouchToPresentMs: lastLatency,
      meanTouchToPresentMs: latencies.isEmpty ? 0 : latencies.reduce(0, +) / Double(latencies.count),
      worstTouchToPresentMs: worstLatency,
      samplesPerFrame: busy.isEmpty ? 0 : Double(busy.reduce(0) { $0 + $1.samples }) / Double(busy.count),
      predicted: lastPredicted,
      cpuMs: busy.isEmpty ? 0 : busy.reduce(0) { $0 + $1.cpu } / Double(busy.count) * 1000,
      worstCpuMs: worstCpu * 1000,
      frames: total)
  }
}

/// The cheap latency wins, each switchable, so a reviewer or the owner can compare them on the iPad from the
/// debug menu. The defaults are the choices the plan argues for.
public struct LatencyPolicy: Equatable {
  /// Draw the system's predicted touches as a provisional tail (never committed).
  public var usePredictedTouches: Bool
  /// Consume the samples that arrived since the last frame at the start of the display link's tick, so the
  /// frame shows the newest; off: consume each touch event as it arrives (more main-thread work, same frame).
  public var consumeAtFrameStart: Bool
  /// `CAMetalLayer.maximumDrawableCount`: 2 shortens the queue by a frame at the cost of less slack for a slow frame (valid: 2 or 3).
  /// Default 3: on the simulator, writing over a page of 3 000 or 10 000 strokes with 2 drawables blocked the main
  /// thread in `nextDrawable` for 10-26 ms in the worst frame of every run (3-4 ms with 3); the iPad decides
  /// whether 2 is worth it (debug menu "latency").
  public var maximumDrawableCount: Int

  public init(usePredictedTouches: Bool = true, consumeAtFrameStart: Bool = true, maximumDrawableCount: Int = 3) {
    self.usePredictedTouches = usePredictedTouches
    self.consumeAtFrameStart = consumeAtFrameStart
    self.maximumDrawableCount = min(max(maximumDrawableCount, 2), 3)
  }

  public static let lowLatency = LatencyPolicy()
  /// What step 2 did: no prediction, samples consumed on arrival, three drawables.
  public static let baseline = LatencyPolicy(usePredictedTouches: false, consumeAtFrameStart: false, maximumDrawableCount: 3)
}
