#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import InkCore

/// The Apple Pencil's own recognizer (and the finger's, when "draw with Pencil only" is off): it reports the stylus
/// as every coalesced sample, with force, tilt and the estimation index of a force that is still to come, plus the
/// system's predicted samples, and decides nothing about the page. It never fails and never waits.
///
/// Which touch draws is the `TouchArbiter`'s decision (palms, the grace after the Pencil, one finger or two); the
/// recognizer asks it, and when the arbiter changes its mind about the touch that is drawing (a second finger
/// landed, the Pencil came down) the stroke is interrupted and committed. Finger movement is a separate
/// recognizer (`MovementGestureRecognizer`); the two run side by side.
final class StylusGestureRecognizer: UIGestureRecognizer, TouchArbiterObserver {
  private let arbiter: TouchArbiter
  private let queue: StylusInputQueue
  private var tracked: UITouch?
  private var trackedKind = StylusKind.pencil
  private var down: Set<ObjectIdentifier> = []
  /// The Pencil touched down (at the event's time): the page stops coasting at once, not a frame later.
  var onPencilDown: ((TimeInterval) -> Void)?

  init(arbiter: TouchArbiter, queue: StylusInputQueue) {
    self.arbiter = arbiter
    self.queue = queue
    super.init(target: nil, action: nil)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue), NSNumber(value: UITouch.TouchType.direct.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    arbiter.observers.add(self)
  }

  // MARK: Touches

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      down.insert(ObjectIdentifier(touch))
      let id = Self.id(touch)
      if touch.type == .pencil {
        arbiter.pencilBegan(id, at: event.timestamp)
        onPencilDown?(event.timestamp)
        if tracked == nil { begin(touch, kind: .pencil, event: event) }
      } else {
        let point = touch.location(in: view)
        let role = arbiter.fingerBegan(id, majorRadius: Double(touch.majorRadius), at: event.timestamp, position: Vec2(Double(point.x), Double(point.y)))
        if role == .stylus, tracked == nil { begin(touch, kind: .finger, event: event) }
      }
    }
    if state == .possible { state = .began } else { state = .changed }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      if touch === tracked {
        let (samples, predicted) = collect(touch, event: event)
        queue.enqueue(.moved(StylusBatch(kind: trackedKind, samples: samples, predicted: predicted)))
      } else if touch.type != .pencil {
        arbiter.fingerMoved(Self.id(touch), majorRadius: Double(touch.majorRadius))
      }
    }
    if state == .began || state == .changed { state = .changed }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      down.remove(ObjectIdentifier(touch))
      let id = Self.id(touch)
      if touch === tracked {
        let (samples, _) = collect(touch, event: event, includePredicted: false)
        tracked = nil
        queue.enqueue(.ended(StylusBatch(kind: trackedKind, samples: samples)))
      }
      if touch.type == .pencil { arbiter.pencilEnded(id, at: event.timestamp) } else { arbiter.fingerEnded(id) }
    }
    finishIfIdle()
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      down.remove(ObjectIdentifier(touch))
      let id = Self.id(touch)
      if touch === tracked {
        tracked = nil
        queue.enqueue(.cancelled(.systemCancelled))
      }
      if touch.type == .pencil { arbiter.pencilEnded(id, at: event.timestamp) } else { arbiter.fingerEnded(id) }
    }
    finishIfIdle()
  }

  /// The Pencil's real force (or angles) for a sample reported earlier as an estimate.
  override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
    for touch in touches {
      guard let index = touch.estimationUpdateIndex?.intValue else { continue }
      let maximum = Double(touch.maximumPossibleForce)
      queue.enqueue(.force(index: index, force: maximum > 0 ? Double(touch.force) / maximum : 0))
    }
  }

  override func reset() {
    tracked = nil
    down.removeAll()
  }

  // MARK: The arbiter changed its mind

  func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter) {
    guard let touch = tracked, trackedKind == .finger, arbiter.role(of: Self.id(touch)) != .stylus else { return }
    // A second finger landed, or the Pencil did: the finger that was drawing is a moving finger (or nothing) now.
    tracked = nil
    queue.enqueue(.cancelled(.secondFinger))
  }

  // MARK: Samples

  private func begin(_ touch: UITouch, kind: StylusKind, event: UIEvent) {
    tracked = touch
    trackedKind = kind
    let (samples, predicted) = collect(touch, event: event)
    queue.enqueue(.began(StylusBatch(kind: kind, samples: samples, predicted: predicted)))
  }

  private func collect(_ touch: UITouch, event: UIEvent, includePredicted: Bool = true) -> ([ViewSample], [ViewSample]) {
    let coalesced = event.coalescedTouches(for: touch) ?? [touch]
    let samples = coalesced.map { sample($0) }
    var predicted: [ViewSample] = []
    if includePredicted, queue.policy.usePredictedTouches {
      predicted = (event.predictedTouches(for: touch) ?? []).map { sample($0) }
    }
    return (samples, predicted)
  }

  /// The position is `preciseLocation`: `location` is rounded to the screen's pixel grid (half a point at 2x),
  /// which the stroke builder's 0.2 pt fit follows into a staircase of up to half a device pixel along the
  /// edge (the "grainy" edges of step 3; EdgeSmoothnessTests measures it). A finger gets its regular location.
  private func sample(_ touch: UITouch) -> ViewSample {
    let point = view.map { touch.preciseLocation(in: $0) } ?? touch.preciseLocation(in: nil)
    let maximum = Double(touch.maximumPossibleForce)
    let hasForce = maximum > 0
    let isPencil = touch.type == .pencil
    return ViewSample(
      position: Vec2(Double(point.x), Double(point.y)),
      time: touch.timestamp,
      force: hasForce ? Double(touch.force) / maximum : 0,
      hasForce: hasForce,
      altitude: isPencil ? Double(touch.altitudeAngle) : .pi / 2,
      azimuth: isPencil ? Double(touch.azimuthAngle(in: view)) : 0,
      estimationIndex: touch.estimatedPropertiesExpectingUpdates.contains(.force) ? touch.estimationUpdateIndex?.intValue : nil)
  }

  private func finishIfIdle() {
    if down.isEmpty && (state == .began || state == .changed) { state = .ended }
  }

  static func id(_ touch: UITouch) -> Int { ObjectIdentifier(touch).hashValue }
}
#endif
