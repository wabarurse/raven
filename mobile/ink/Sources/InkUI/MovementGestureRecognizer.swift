#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import simd
import InkCore

/// One recognizer for every finger movement: it never waits, never fails and never decides
/// between pan and pinch. It reports the fingers as they are (centroid and spread of the direct
/// touches), and the movement controller makes pan, zoom and both at once out of that.
///
/// Why not UIPanGestureRecognizer + UIPinchGestureRecognizer or a UIScrollView: those need a
/// slop before they begin (content lags the finger), report pan and pinch separately (so two
/// fingers moving and spreading is two half-correct gestures), and share touches with whatever
/// draws (the problem ravenh spent PRs on). A Pencil never reaches this recognizer: only
/// `.direct` touches are allowed, so ink and movement cannot fight.
final class MovementGestureRecognizer: UIGestureRecognizer {
  var onBegan: (() -> Void)?
  var onSample: ((TouchSample, TimeInterval) -> Void)?
  var onEnded: ((TimeInterval) -> Void)?
  var onCancelled: ((TimeInterval) -> Void)?

  private var active: [UITouch] = []

  init() {
    super.init(target: nil, action: nil)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches where !active.contains(where: { $0 === touch }) { active.append(touch) }
    if state == .possible {
      state = .began
      onBegan?()
    } else {
      state = .changed
    }
    report(at: event.timestamp)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard state == .began || state == .changed else { return }
    state = .changed
    report(at: event.timestamp)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    active.removeAll { touch in touches.contains(where: { $0 === touch }) }
    if active.isEmpty {
      state = .ended
      onEnded?(event.timestamp)
    } else {
      state = .changed
      report(at: event.timestamp)
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    active.removeAll()
    state = .cancelled
    onCancelled?(event.timestamp)
  }

  override func reset() {
    active.removeAll()
  }

  private func report(at time: TimeInterval) {
    guard let view, !active.isEmpty else { return }
    let points = active.map { touch -> Vec2 in
      let p = touch.location(in: view)
      return Vec2(Double(p.x), Double(p.y))
    }
    let centroid = points.reduce(Vec2.zero, +) / Double(points.count)
    let spread = points.count > 1 ? points.map { simd_length($0 - centroid) }.reduce(0, +) / Double(points.count) : 0
    onSample?(TouchSample(centroid: centroid, spread: spread, count: points.count), time)
  }
}
#endif
