import Foundation

public protocol PullToAddDelegate: AnyObject {
  /// A pull past the end of the last page was released after being held past the threshold.
  func pullToAddDidRequestPage(_ pull: PullToAdd)
}

/// Observer protocol for the hint's state: it flips to "release to add page" after a dwell, which
/// may happen with no camera movement to announce it.
public protocol PullToAddObserver: AnyObject {
  func pullToAddDidChange(_ pull: PullToAdd)
}

/// Pull up past the end of the last page and release to add a page.
///
/// It owns nothing of the physics: it reads the driver's `bottomOvershoot` (how far the page is
/// pulled past its end, in screen points) at every touch sample, and asks its delegate for a page
/// when the fingers lift while the pull is armed. A pull is armed once it has stayed past the
/// threshold for `dwell` seconds: a flick at the end of the notebook crosses the threshold for a few
/// milliseconds before it lifts and must not add a page (measured: three flicks on a one-page
/// notebook made four pages).
public final class PullToAdd: MovementTouchObserver {
  /// Past this many screen points of bottom overscroll (as shown) a release adds a page: where `MovementTuning.pullFingerDistance`
  /// of finger puts the band on this driver's screen (`MovementTuning.pullThreshold`)...
  public var threshold: Double { MovementTuning.pullThreshold(viewportHeight: driver?.camera.viewport.y ?? 0) }
  /// ...once the pull has stayed past it this long (seconds).
  public static let dwell = MovementTuning.pullDwell

  public weak var delegate: PullToAddDelegate?
  public let observers = ObserverList<PullToAddObserver>()
  private weak var driver: MovementDriver?
  private var pastSince: TimeInterval?
  private var lastTouchTime: TimeInterval = 0
  private var touching = false
  /// "Now" in the touch timestamps' clock, and a way to be called back later: the hint must arm while a
  /// finger rests past the threshold, and a resting finger sends no samples (and the display link
  /// sleeps), so the object asks to be called at the end of the dwell. Replaceable, so a test needs no real time.
  private let clock: () -> TimeInterval
  private let schedule: (TimeInterval, @escaping () -> Void) -> Void

  public init(
    driver: MovementDriver,
    clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
  ) {
    self.driver = driver
    self.clock = clock
    self.schedule = schedule
    driver.touchObservers.add(self)
  }

  /// 0 at rest, 1 when a release would add a page: how far the bottom is pulled, over the threshold.
  public var progress: Double {
    guard let driver, driver.phase != .idle else { return 0 }
    return min(max(driver.bottomOvershoot, 0) / max(threshold, 1), 1.5)
  }

  /// A release now would add a page.
  public var isArmed: Bool { touching && armed(at: lastTouchTime) }

  private func armed(at time: TimeInterval) -> Bool {
    guard let since = pastSince else { return false }
    return time - since >= Self.dwell
  }

  public func movement(_ source: CameraSource, didApplyTouchesAt time: TimeInterval) {
    let wasArmed = isArmed
    touching = true
    lastTouchTime = time
    if let driver, driver.bottomOvershoot >= threshold {
      if pastSince == nil {
        pastSince = time
        armAfterDwell(since: time)
      }
    } else {
      pastSince = nil
    }
    if isArmed != wasArmed { observers.notify { $0.pullToAddDidChange(self) } }
  }

  /// A finger that rests past the threshold sends no more samples, so nothing would ever tell the hint
  /// that the dwell has passed: check once when it has, and arm if the pull is still held.
  private func armAfterDwell(since: TimeInterval) {
    schedule(Self.dwell) { [weak self] in
      guard let self, self.touching, self.pastSince == since else { return }
      let wasArmed = self.isArmed
      self.lastTouchTime = max(self.lastTouchTime, self.clock())
      if self.isArmed != wasArmed { self.observers.notify { $0.pullToAddDidChange(self) } }
    }
  }

  public func movement(_ source: CameraSource, didEndTouchesAt time: TimeInterval, cancelled: Bool) {
    let request = !cancelled && armed(at: time)
    touching = false
    pastSince = nil
    if request { delegate?.pullToAddDidRequestPage(self) }
    observers.notify { $0.pullToAddDidChange(self) }
  }
}
