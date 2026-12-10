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
/// movement is cancelled: the page settles where it is, with no momentum.
final class MovementGestureRecognizer: UIGestureRecognizer, TouchArbiterObserver {
  var onBegan: (() -> Void)?
  var onSample: ((TouchSample, TimeInterval) -> Void)?
  var onEnded: ((TimeInterval) -> Void)?
  var onCancelled: ((TimeInterval) -> Void)?
  /// Whether a touch landed on the selection's menu (such a touch is the menu's until a second finger joins it).
  var isOnMenu: ((UITouch) -> Bool)?

  private let arbiter: TouchArbiter
  /// Every finger down (whatever its role): the roles can change under them.
  private var held: [UITouch] = []
  private var moving = false

  init(arbiter: TouchArbiter) {
    self.arbiter = arbiter
    super.init(target: nil, action: nil)
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    arbiter.observers.add(self)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches where !held.contains(where: { $0 === touch }) {
      held.append(touch)
      let point = touch.location(in: view)
      arbiter.fingerBegan(StylusGestureRecognizer.id(touch), majorRadius: Double(touch.majorRadius), at: event.timestamp, position: Vec2(Double(point.x), Double(point.y)), onMenu: isOnMenu?(touch) ?? false)
    }
    if state == .possible { state = .began } else { state = .changed }
    refresh(at: event.timestamp)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches { arbiter.fingerMoved(StylusGestureRecognizer.id(touch), majorRadius: Double(touch.majorRadius)) }
    guard state == .began || state == .changed else { return }
    state = .changed
    refresh(at: event.timestamp)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    let lifted = held.filter { touch in touches.contains(where: { $0 === touch }) }
    held.removeAll { touch in touches.contains(where: { $0 === touch }) }
    let remaining = movingTouches()
    for touch in lifted { arbiter.fingerEnded(StylusGestureRecognizer.id(touch)) }
    if remaining.isEmpty {
      if moving {
        moving = false
        onEnded?(event.timestamp)
      }
      if held.isEmpty { state = .ended }
    } else {
      state = .changed
      report(remaining, at: event.timestamp)
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in held { arbiter.fingerEnded(StylusGestureRecognizer.id(touch)) }
    held.removeAll()
    if moving {
      moving = false
      onCancelled?(event.timestamp)
    }
    state = .cancelled
  }

  override func reset() {
    held.removeAll()
    moving = false
  }

  /// The Pencil came down, a palm was recognised, a second finger turned a drawing finger into a moving one.
  func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter) {
    refresh(at: ProcessInfo.processInfo.systemUptime, rolesChanged: true)
  }

  // MARK: Reporting

  private func movingTouches() -> [UITouch] {
    held.filter { arbiter.role(of: StylusGestureRecognizer.id($0)) == .movement }
  }

  private func refresh(at time: TimeInterval, rolesChanged: Bool = false) {
    let list = movingTouches()
    if list.isEmpty {
      if moving {
        moving = false
        onCancelled?(time)
      }
      return
    }
    if !moving {
      moving = true
      onBegan?()
    }
    report(list, at: time)
  }

  private func report(_ list: [UITouch], at time: TimeInterval) {
    guard let view, !list.isEmpty else { return }
    let points = list.map { touch -> Vec2 in
      let p = touch.location(in: view)
      return Vec2(Double(p.x), Double(p.y))
    }
    let centroid = points.reduce(Vec2.zero, +) / Double(points.count)
    let spread = points.count > 1 ? points.map { simd_length($0 - centroid) }.reduce(0, +) / Double(points.count) : 0
    onSample?(TouchSample(centroid: centroid, spread: spread, count: points.count), time)
  }
}
#endif
