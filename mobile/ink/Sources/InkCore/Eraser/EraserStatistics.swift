import Foundation

/// The eraser's numbers for the HUD and the test readout: how much work each batch of samples took and what it did.
public struct EraserSnapshot: Equatable {
  /// Batches processed since the eraser last went down (a batch is the samples of one frame), their mean and worst CPU (ms).
  public var batches: Int
  public var cpuMs: Double
  public var worstCpuMs: Double
  /// Strokes the grid offered in the last batch, and in total since the eraser went down.
  public var candidates: Int
  public var candidatesTotal: Int
  /// Strokes cut into pieces, strokes removed whole, pieces made: since the eraser went down.
  public var cut: Int
  public var removed: Int
  public var fragments: Int

  public static let empty = EraserSnapshot(batches: 0, cpuMs: 0, worstCpuMs: 0, candidates: 0, candidatesTotal: 0, cut: 0, removed: 0, fragments: 0)
}

/// Collects the eraser's numbers. Main thread only. Started afresh when the eraser goes down, so the HUD shows the gesture in progress or the last one.
public final class EraserStatistics {
  private var snapshotValue = EraserSnapshot.empty
  private var cpuTotal = 0.0

  public init() {}

  public var snapshot: EraserSnapshot { snapshotValue }

  public func reset() {
    snapshotValue = .empty
    cpuTotal = 0
  }

  /// One batch: it took `cpu` seconds, the grid offered `candidates` strokes, `cut` were cut into `fragments` pieces, `removed` removed whole.
  public func record(cpu: TimeInterval, candidates: Int, cut: Int, removed: Int, fragments: Int) {
    snapshotValue.batches += 1
    cpuTotal += cpu
    snapshotValue.cpuMs = cpuTotal / Double(snapshotValue.batches) * 1000
    snapshotValue.worstCpuMs = max(snapshotValue.worstCpuMs, cpu * 1000)
    snapshotValue.candidates = candidates
    snapshotValue.candidatesTotal += candidates
    snapshotValue.cut += cut
    snapshotValue.removed += removed
    snapshotValue.fragments += fragments
  }
}
