import Foundation
import simd

/// Told what the fingers that move the page do: the movement controller's input.
public protocol MovementTouchFilterDelegate: AnyObject {
  /// The first moving finger of a gesture (or the first after the arbiter took them all away).
  func movementTouchFilterDidBegin(_ filter: MovementTouchFilter)
  func movementTouchFilter(_ filter: MovementTouchFilter, didSample sample: TouchSample, at time: TimeInterval)
  /// The last moving finger lifted: momentum.
  func movementTouchFilter(_ filter: MovementTouchFilter, didEndAt time: TimeInterval)
  /// The arbiter took the last moving finger away (the Pencil landed, a palm grew) or the system cancelled the
  /// touches: the page settles where it is, with no momentum.
  func movementTouchFilter(_ filter: MovementTouchFilter, didCancelAt time: TimeInterval)
}

/// Nothing is held back: every sample of every moving finger goes to the movement controller at once (the first frame after fingers move is the
/// first frame the page moves, at every speed, for one finger or two). A two-finger double tap (undo) that moved the page a little is undone by
/// the view controller putting the camera back where the first tap found it (`GestureCameraMemory`), and `suppressUntilIdle` makes the fingers
/// that are still down move nothing once the double tap is recognised. (A first version held a two-finger touch back for a dead zone so that a
/// tap's jitter did not flinch the page; it made every pinch start 40-300 ms late and jump at release, and is gone.)
///
/// The finger recognizer's bookkeeping without UIKit: every finger down (whatever its role, the roles can change
/// under them), the arbiter asked which of them move the page, and a `TouchSample` (centroid and spread of the
/// moving fingers only) whenever they move or the set changes. Pure, so a test replays a real pinch, radii and all.
public final class MovementTouchFilter: TouchArbiterObserver {
  public weak var delegate: MovementTouchFilterDelegate?
  /// Where a finger is now (the recognizer reads the live touch); falls back to the last position reported.
  public var locate: ((Int) -> Vec2?)?
  /// The clock of a role change that comes from outside a touch event (the other recognizer's event).
  public var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

  private let arbiter: TouchArbiter
  private var held: [Int] = []
  private var positions: [Int: Vec2] = [:]
  public private(set) var isMoving = false
  /// The fingers down now are not the page's any more (a double tap was recognised): nothing is reported until they are all up.
  private var suppressed = false

  /// A two-finger double tap was recognised: the page settles where it is, with no momentum, and the fingers still down move nothing.
  public func suppressUntilIdle(at time: TimeInterval) {
    suppressed = !held.isEmpty
    if isMoving {
      isMoving = false
      delegate?.movementTouchFilter(self, didCancelAt: time)
    }
  }

  public init(arbiter: TouchArbiter) {
    self.arbiter = arbiter
    arbiter.observers.add(self)
  }

  /// Every finger down, moving the page or not.
  public var heldCount: Int { held.count }

  public func began(_ id: Int, at position: Vec2, majorRadius: Double, time: TimeInterval) {
    positions[id] = position
    if !held.contains(id) {
      held.append(id)
      arbiter.fingerBegan(id, majorRadius: majorRadius, at: time, position: position)
    }
  }

  public func moved(_ id: Int, to position: Vec2, majorRadius: Double) {
    positions[id] = position
    arbiter.fingerMoved(id, majorRadius: majorRadius)
  }

  /// After a batch of `began` or `moved` calls (one touch event): one sample for the batch.
  public func commit(at time: TimeInterval) { refresh(at: time) }

  public func ended(_ ids: [Int], at time: TimeInterval) {
    held.removeAll { ids.contains($0) }
    if held.isEmpty { suppressed = false }
    for id in ids { positions.removeValue(forKey: id) }
    for id in ids { arbiter.fingerEnded(id) }
    let remaining = movingFingers()
    if remaining.isEmpty {
      if isMoving {
        isMoving = false
        delegate?.movementTouchFilter(self, didEndAt: time)
      }
    } else if !suppressed {
      report(remaining, at: time)
    }
  }

  public func cancelled(at time: TimeInterval) {
    for id in held { arbiter.fingerEnded(id) }
    held.removeAll()
    positions.removeAll()
    if isMoving {
      isMoving = false
      delegate?.movementTouchFilter(self, didCancelAt: time)
    }
  }

  /// The recognizer was reset by the system: forget the fingers without telling anyone.
  public func reset() {
    held.removeAll()
    positions.removeAll()
    isMoving = false
  }

  public func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter) { refresh(at: now()) }

  // MARK: Reporting

  private func movingFingers() -> [Int] { held.filter { arbiter.role(of: $0) == .movement } }

  private func refresh(at time: TimeInterval) {
    if suppressed { return }
    let list = movingFingers()
    if list.isEmpty {
      if isMoving {
        isMoving = false
        delegate?.movementTouchFilter(self, didCancelAt: time)
      }
      return
    }
    if !isMoving {
      isMoving = true
      delegate?.movementTouchFilterDidBegin(self)
    }
    report(list, at: time)
  }

  private func report(_ list: [Int], at time: TimeInterval) {
    let points = list.compactMap { id in locate?(id) ?? positions[id] }
    guard !points.isEmpty else { return }
    delegate?.movementTouchFilter(self, didSample: Self.sample(points), at: time)
  }

  /// Centroid and mean distance from it (zero for one finger): the pinch scale is the ratio of two spreads.
  public static func sample(_ points: [Vec2]) -> TouchSample {
    let centroid = points.reduce(Vec2.zero, +) / Double(points.count)
    let spread = points.count > 1 ? points.map { simd_length($0 - centroid) }.reduce(0, +) / Double(points.count) : 0
    return TouchSample(centroid: centroid, spread: spread, count: points.count)
  }
}
