#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import simd
import InkCore

/// One recognizer for every finger movement: it never waits, never fails and never decides
/// between pan and pinch. It reports the fingers as they are (centroid and spread of the moving touches),
/// and the movement controller makes pan, zoom and both at once out of that.
///
/// Why not UIPanGestureRecognizer + UIPinchGestureRecognizer or a UIScrollView: those need a
/// slop before they begin (content lags the finger), report pan and pinch separately (so two
/// fingers moving and spreading is two half-correct gestures), and share touches with whatever
/// draws (the problem ravenh spent PRs on). A Pencil never reaches this recognizer: only
/// `.direct` touches are allowed, so ink and movement cannot fight.
///
/// Which fingers move the page is the `TouchArbiter`'s decision, not this class's: a palm, a finger that
/// landed while the Pencil was down (or just after), and (with "draw with Pencil only" off) a lone finger
/// that draws, are not reported. When the arbiter takes a finger away (the Pencil lands during a pan), the
/// movement is cancelled: the page settles where it is, with no momentum. The bookkeeping (which fingers are
/// down, which of them move the page, their centroid and spread) is `MovementTouchFilter`'s, in InkCore, so the
/// unit tests replay real pinches through the same code; this class only feeds it UIKit's touches.
final class MovementGestureRecognizer: UIGestureRecognizer, MovementTouchFilterDelegate {
  var onBegan: (() -> Void)?
  var onSample: ((TouchSample, TimeInterval) -> Void)?
  var onEnded: ((TimeInterval) -> Void)?
  var onCancelled: ((TimeInterval) -> Void)?

  private let filter: MovementTouchFilter
  /// Every finger down (whatever its role), for reading their live positions.
  private var held: [Int: UITouch] = [:]

  init(arbiter: TouchArbiter) {
    filter = MovementTouchFilter(arbiter: arbiter)
    super.init(target: nil, action: nil)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    filter.delegate = self
    filter.locate = { [weak self] id in
      guard let self, let touch = self.held[id], let view = self.view else { return nil }
      let p = touch.location(in: view)
      return Vec2(Double(p.x), Double(p.y))
    }
  }

  /// A two-finger double tap was recognised (by the other recognizer): the fingers still down are not the page's.
  func suppressMovement(at time: TimeInterval) { filter.suppressUntilIdle(at: time) }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      let id = StylusGestureRecognizer.id(touch)
      held[id] = touch
      filter.began(id, at: position(touch), majorRadius: Double(touch.majorRadius), time: event.timestamp)
    }
    if state == .possible { state = .began } else { state = .changed }
    filter.commit(at: event.timestamp)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches { filter.moved(StylusGestureRecognizer.id(touch), to: position(touch), majorRadius: Double(touch.majorRadius)) }
    guard state == .began || state == .changed else { return }
    state = .changed
    filter.commit(at: event.timestamp)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    let ids = touches.map { StylusGestureRecognizer.id($0) }
    for id in ids { held.removeValue(forKey: id) }
    filter.ended(ids, at: event.timestamp)
    state = held.isEmpty ? .ended : .changed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    held.removeAll()
    filter.cancelled(at: event.timestamp)
    state = .cancelled
  }

  override func reset() {
    held.removeAll()
    filter.reset()
  }

  private func position(_ touch: UITouch) -> Vec2 {
    let p = touch.location(in: view)
    return Vec2(Double(p.x), Double(p.y))
  }

  // MARK: MovementTouchFilterDelegate

  func movementTouchFilterDidBegin(_ filter: MovementTouchFilter) { onBegan?() }
  func movementTouchFilter(_ filter: MovementTouchFilter, didSample sample: TouchSample, at time: TimeInterval) { onSample?(sample, time) }
  func movementTouchFilter(_ filter: MovementTouchFilter, didEndAt time: TimeInterval) { onEnded?(time) }
  func movementTouchFilter(_ filter: MovementTouchFilter, didCancelAt time: TimeInterval) { onCancelled?(time) }
}
#endif
