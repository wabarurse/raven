#if canImport(UIKit)
import UIKit
import QuartzCore

/// The display link, asleep unless something needs a frame. `wake()` unpauses it, `sleep()`
/// pauses it, and a paused link costs nothing: that is the whole "no draw calls while idle" rule.
final class RenderLoop {
  /// Breaks the retain cycle CADisplayLink makes with its target.
  private final class Target: NSObject {
    weak var owner: RenderLoop?
    @objc func fire(_ link: CADisplayLink) { owner?.onFrame(link) }
  }

  private let onFrame: (CADisplayLink) -> Void
  private let target = Target()
  private var link: CADisplayLink?

  init(onFrame: @escaping (CADisplayLink) -> Void) {
    self.onFrame = onFrame
    target.owner = self
  }

  deinit { link?.invalidate() }

  var isAsleep: Bool { link?.isPaused ?? true }

  func wake() {
    if link == nil {
      let link = CADisplayLink(target: target, selector: #selector(Target.fire(_:)))
      // 120 Hz where the screen can (ProMotion iPad); the system lowers it when it must.
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      link.add(to: .main, forMode: .common)
      self.link = link
    }
    link?.isPaused = false
  }

  func sleep() { link?.isPaused = true }

  func invalidate() {
    link?.invalidate()
    link = nil
  }
}
#endif
