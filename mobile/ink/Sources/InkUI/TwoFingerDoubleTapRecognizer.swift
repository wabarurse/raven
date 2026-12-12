#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import InkCore

/// Two fingers tapping twice = undo, in every tool. It only listens: it never fails a touch, never delays or cancels one, never changes the
/// arbiter (the pen, the movement and this run side by side), and the rule of what a tap is lives in `TwoFingerDoubleTap`. The Pencil is not
/// its (`.direct` touches only), and touches beside a Pencil that is down, or palm-sized ones, are not counted (the writing hand rests on the glass).
final class TwoFingerDoubleTapRecognizer: UIGestureRecognizer {
  /// The second tap of the pair is over; the argument is the touch event's own timestamp (the latency readout measures from it).
  var onDoubleTap: ((TimeInterval) -> Void)?
  private let detector: TwoFingerDoubleTap
  /// The first finger of a possible tap landed (the camera is snapshotted for the restore).
  var onGroupBegan: (() -> Void)? {
    get { detector.onGroupBegan }
    set { detector.onGroupBegan = newValue }
  }
  private let arbiter: TouchArbiter

  init(arbiter: TouchArbiter) {
    self.arbiter = arbiter
    detector = TwoFingerDoubleTap(palmRadius: arbiter.palmRadius)
    super.init(target: nil, action: nil)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  private func position(_ touch: UITouch) -> Vec2 {
    let p = view.map { touch.location(in: $0) } ?? touch.location(in: nil)
    return Vec2(Double(p.x), Double(p.y))
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      detector.began(StylusGestureRecognizer.id(touch), at: position(touch), radius: Double(touch.majorRadius), pencilDown: arbiter.isPencilDown, time: event.timestamp)
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches { detector.moved(StylusGestureRecognizer.id(touch), to: position(touch), radius: Double(touch.majorRadius)) }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    var done = false
    for touch in touches { if detector.ended(StylusGestureRecognizer.id(touch), time: event.timestamp) { done = true } }
    if done { onDoubleTap?(event.timestamp) }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { detector.cancelled() }

  override func reset() {}
}
#endif
