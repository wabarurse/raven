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

/// **A two-finger tap is not a pinch.** While two fingers could still be a TAP (a short touch, each finger within `holdOffTravel` of where
/// it landed) their samples are held back: the page does not zoom or pan under a two-finger double tap (the gesture for undo), however much the
/// fingers jitter apart or land a few milliseconds from each other. The first sample that shows a real pinch or pan (a finger past
/// `holdOffTravel`, or the touch older than `holdOffTime`) releases the gesture: the first held sample is delivered first and then the
/// current one, so the pinch is exactly the one it would have been, with the threshold's travel applied in one step; lifting the fingers while still held back settles the page where it is, with no
/// momentum. One finger is never held back: a one-finger pan has no lag.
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
  /// How long (seconds) and how far (view points, per finger) two fingers can be a tap, so that nothing moves.
  public static let holdOffTime = 0.35
  public static let holdOffTravel = 20.0
  private var starts: [Int: Vec2] = [:]
  private var groupStart: TimeInterval = 0
  /// The gesture has shown itself a pinch or a pan (or a one-finger one): its samples go through.
  private var released = false
  /// Samples of this gesture have been held back.
  private var withheld = false
  /// The first sample held back, delivered at release so that no travel is lost.
  private var firstHeld: (sample: TouchSample, time: TimeInterval)?

  public init(arbiter: TouchArbiter) {
    self.arbiter = arbiter
    arbiter.observers.add(self)
  }

  /// Every finger down, moving the page or not.
  public var heldCount: Int { held.count }

  public func began(_ id: Int, at position: Vec2, majorRadius: Double, time: TimeInterval) {
    positions[id] = position
    if !held.contains(id) {
      starts[id] = position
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
    for id in ids { positions.removeValue(forKey: id); starts.removeValue(forKey: id) }
    for id in ids { arbiter.fingerEnded(id) }
    let remaining = movingFingers()
    if remaining.isEmpty {
      if isMoving {
        isMoving = false
        // Fingers that never moved the page (a tap) leave it where it is.
        if withheld && !released { delegate?.movementTouchFilter(self, didCancelAt: time) } else { delegate?.movementTouchFilter(self, didEndAt: time) }
      }
    } else {
      report(remaining, at: time)
    }
  }

  public func cancelled(at time: TimeInterval) {
    for id in held { arbiter.fingerEnded(id) }
    held.removeAll()
    positions.removeAll()
    starts.removeAll()
    if isMoving {
      isMoving = false
      delegate?.movementTouchFilter(self, didCancelAt: time)
    }
  }

  /// The recognizer was reset by the system: forget the fingers without telling anyone.
  public func reset() {
    held.removeAll()
    positions.removeAll()
    starts.removeAll()
    isMoving = false
  }

  public func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter) { refresh(at: now()) }

  // MARK: Reporting

  private func movingFingers() -> [Int] { held.filter { arbiter.role(of: $0) == .movement } }

  private func refresh(at time: TimeInterval) {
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
      groupStart = time
      released = false
      withheld = false
      firstHeld = nil
      delegate?.movementTouchFilterDidBegin(self)
    }
    report(list, at: time)
  }

  private func report(_ list: [Int], at time: TimeInterval) {
    let points = list.compactMap { id in locate?(id) ?? positions[id] }
    guard !points.isEmpty else { return }
    if !released && (list.count >= 2 || withheld) {
      let stillATap = time - groupStart <= Self.holdOffTime && list.allSatisfy { id in
        guard let start = starts[id], let now = locate?(id) ?? positions[id] else { return true }
        return simd_distance(start, now) <= Self.holdOffTravel
      }
      if stillATap {
        withheld = true
        if firstHeld == nil { firstHeld = (Self.sample(points), time) }
        return
      }
      released = true
      if let held = firstHeld {
        firstHeld = nil
        delegate?.movementTouchFilter(self, didSample: held.sample, at: held.time)
      }
    }
    delegate?.movementTouchFilter(self, didSample: Self.sample(points), at: time)
  }

  /// Centroid and mean distance from it (zero for one finger): the pinch scale is the ratio of two spreads.
  public static func sample(_ points: [Vec2]) -> TouchSample {
    let centroid = points.reduce(Vec2.zero, +) / Double(points.count)
    let spread = points.count > 1 ? points.map { simd_length($0 - centroid) }.reduce(0, +) / Double(points.count) : 0
    return TouchSample(centroid: centroid, spread: spread, count: points.count)
  }
}
