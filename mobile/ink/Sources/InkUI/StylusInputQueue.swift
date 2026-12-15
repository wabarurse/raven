#if canImport(UIKit)
import UIKit
import InkCore

/// Where the Pencil recognizer's samples wait for the frame.
///
/// A Pencil reports at 240 Hz and a display frame comes at 120 Hz at best, so every frame meets at least
/// two samples, and the main thread's touch callbacks would otherwise run the stroke builder twice per frame.
/// With `consumeAtFrameStart` the recognizer only appends here (a few microseconds), and the display link's tick
/// drains the queue as its first act: every sample that arrived before the frame started is consumed, merged into
/// one batch (moves are concatenated, the newest prediction wins), so the builder runs once per frame and the
/// frame draws the newest sample. With it off, each event is delivered as it arrives (what the baseline policy
/// measures against). Either way the frame is the same; what differs is the work on the touch callbacks.
final class StylusInputQueue {
  enum Event {
    case began(StylusBatch)
    case moved(StylusBatch)
    case ended(StylusBatch)
    case cancelled(InterruptReason)
    case force(index: Int, force: Double)
  }

  weak var sink: StylusInputSink?
  var policy = LatencyPolicy.lowLatency
  /// Something arrived (wake the display link).
  var onPending: (() -> Void)?
  /// A stroke is about to start (delivered just before its first batch).
  var onStrokeBegan: (() -> Void)?

  private var pending: [Event] = []
  /// Since the last `takeFrameStats`: CPU spent delivering, samples and predicted samples delivered, and the
  /// timestamp of the newest sample.
  private var cpu = 0.0
  private var samples = 0
  private var predicted = 0
  private var newest: TimeInterval?

  var hasPending: Bool { !pending.isEmpty }

  func enqueue(_ event: Event) {
    if policy.consumeAtFrameStart {
      pending.append(event)
    } else {
      deliver(event)
    }
    onPending?()
  }

  /// Delivers everything that is waiting, as few batches as possible. Called at the start of a frame.
  func drain() {
    guard !pending.isEmpty else { return }
    let events = pending
    pending.removeAll(keepingCapacity: true)
    var merged: StylusBatch?
    func flush() {
      if let batch = merged { deliver(.moved(batch)); merged = nil }
    }
    for event in events {
      if case .moved(let batch) = event {
        if var m = merged {
          m.samples += batch.samples
          m.predicted = batch.predicted
          merged = m
        } else {
          merged = batch
        }
      } else {
        flush()
        deliver(event)
      }
    }
    flush()
  }

  /// What the pen path did since the last call: (CPU seconds, samples, predicted, newest sample time).
  func takeFrameStats() -> (cpu: TimeInterval, samples: Int, predicted: Int, newest: TimeInterval?) {
    defer { cpu = 0; samples = 0; predicted = 0; newest = nil }
    return (cpu, samples, predicted, newest)
  }

  private func deliver(_ event: Event) {
    guard let sink else { return }
    let started = CACurrentMediaTime()
    switch event {
    case .began(let batch):
      onStrokeBegan?()
      account(batch)
      sink.stylusBegan(batch)
    case .moved(let batch):
      account(batch)
      sink.stylusMoved(batch)
    case .ended(let batch):
      account(batch)
      sink.stylusEnded(batch)
    case .cancelled(let reason):
      sink.stylusCancelled(reason)
    case .force(let index, let force):
      sink.stylusForceUpdated(estimationIndex: index, force: force)
    }
    cpu += CACurrentMediaTime() - started
  }

  private func account(_ batch: StylusBatch) {
    samples += batch.samples.count
    predicted = batch.predicted.count
    if let time = batch.samples.last?.time { newest = max(newest ?? time, time) }
  }
}
#endif
