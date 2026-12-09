#if DEBUG
import OSLog
import QuartzCore
import UIKit

/// On-device smoothness readout (plan `.claude/plans/2026-11-17-ravenh-goodnotes-feel.md`,
/// step 2). Debug builds only, and only with the launch argument
/// `-RAVENH_FRAME_HUD 1` (Xcode: Product → Scheme → Edit Scheme → Run →
/// Arguments). Off, nothing here exists: no window, no display link, no recognizer.
///
/// A small pass-through window in the bottom-right corner (clear of the
/// notebook's tool row) shows, over the last
/// two seconds: the display's maximum rate, the frames actually delivered,
/// the 95th-percentile and worst frame time, hitches (a frame later than 1.5 ×
/// the display interval) and, while the Pencil is down, how old each Pencil
/// event already is when the app receives it plus whether UIKit offered
/// predicted touches. Every two seconds the same figures go to the console as
/// one `RAVENH_FRAMES …` line, and every hitch is an os_signpost event
/// ("ravenh" / "frames") for Instruments. It cannot see glass-to-ink latency —
/// that is the slow-motion video in the plan.
///
/// Caveat: its own display link asks for 120 Hz, so ProMotion stays at 120 Hz
/// while it runs; the readout says whether frames are delivered on time, not
/// what rate the system would have picked.
@MainActor
final class FrameHUD: NSObject {
  static let enabled = UserDefaults.standard.bool(forKey: "RAVENH_FRAME_HUD")
  private static var shared: FrameHUD?

  static func installIfRequested() {
    guard enabled, shared == nil else { return }
    let hud = FrameHUD()
    shared = hud
    NotificationCenter.default.addObserver(hud, selector: #selector(sceneDidActivate(_:)),
                                           name: UIScene.didActivateNotification, object: nil)
  }

  private var window: UIWindow?
  private let label = UILabel()
  private var link: CADisplayLink?
  private var last: CFTimeInterval = 0
  private var windowStart: CFTimeInterval = 0
  private var deltas: [Double] = []
  private var interval: Double = 1.0 / 60
  private var eventAges: [Double] = []
  private var predicted = 0
  private var pencilEvents = 0
  private var pencilDown = false
  private let signposter = OSSignposter(subsystem: "ravenh", category: "frames")

  @objc private func sceneDidActivate(_ note: Notification) {
    guard window == nil, let scene = note.object as? UIWindowScene else { return }
    let size = CGSize(width: 272, height: 58)
    let screen = scene.coordinateSpace.bounds
    let frame = CGRect(x: screen.width - size.width - 12, y: screen.height - size.height - 72, width: size.width, height: size.height)
    let window = PassThroughWindow(windowScene: scene)
    window.frame = frame
    window.windowLevel = .statusBar + 1
    window.isUserInteractionEnabled = false
    window.backgroundColor = UIColor.black.withAlphaComponent(0.72)
    window.layer.cornerRadius = 8
    label.frame = window.bounds.insetBy(dx: 8, dy: 4)
    label.numberOfLines = 3
    label.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
    label.textColor = .white
    window.addSubview(label)
    window.isHidden = false
    self.window = window
    // Reads Pencil events on the app's key window without taking part in them.
    if let key = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first {
      let watcher = PencilEventWatcher { [weak self] ages, predicted, down in self?.note(ages: ages, predicted: predicted, down: down) }
      key.addGestureRecognizer(watcher)
    }
    let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  private func note(ages: [Double], predicted: Int, down: Bool) {
    eventAges.append(contentsOf: ages)
    self.predicted += predicted
    pencilEvents += ages.count
    pencilDown = down
  }

  @objc private func tick(_ link: CADisplayLink) {
    interval = link.targetTimestamp - link.timestamp
    if last > 0 {
      let delta = (link.timestamp - last) * 1000
      deltas.append(delta)
      if delta > interval * 1500 { signposter.emitEvent("hitch", "\(Int(delta)) ms, pencil \(self.pencilDown ? "down" : "up")") }
    } else {
      windowStart = link.timestamp
    }
    last = link.timestamp
    guard link.timestamp - windowStart >= 2 else { return }
    let sorted = deltas.sorted()
    let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    let worst = sorted.last ?? 0
    let hitches = sorted.filter { $0 > interval * 1500 }.count
    let fps = Double(deltas.count) / max(0.001, link.timestamp - windowStart)
    let ages = eventAges.sorted()
    let ageP50 = ages.isEmpty ? 0 : ages[ages.count / 2], ageP95 = ages.isEmpty ? 0 : ages[min(ages.count - 1, Int(Double(ages.count) * 0.95))]
    let max = window?.windowScene?.screen.maximumFramesPerSecond ?? 0
    label.text = String(format: "%d Hz max · %.0f fps · %d hitches\nframe p95 %.1f ms · worst %.1f ms\npencil age p50 %.1f p95 %.1f · pred %d",
                        max, fps, hitches, p95, worst, ageP50, ageP95, predicted)
    NSLog("RAVENH_FRAMES max_hz=%d fps=%.0f p95_ms=%.1f worst_ms=%.1f hitches=%d pencil_events=%d pencil_age_p50_ms=%.1f pencil_age_p95_ms=%.1f predicted=%d",
          max, fps, p95, worst, hitches, pencilEvents, ageP50, ageP95, predicted)
    deltas.removeAll(keepingCapacity: true)
    eventAges.removeAll(keepingCapacity: true)
    predicted = 0
    pencilEvents = 0
    windowStart = link.timestamp
  }
}

/// Never hit-tested: touches go to the app underneath.
private final class PassThroughWindow: UIWindow {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

/// A recognizer that never recognises and never delays, cancels or prevents
/// anything (the `HnoteTouchTypeWatcher` pattern): it only times Pencil events.
/// Age = now − `UITouch.timestamp` of each coalesced sample (same clock as
/// `CACurrentMediaTime`).
private final class PencilEventWatcher: UIGestureRecognizer {
  private let report: ([Double], Int, Bool) -> Void
  init(report: @escaping ([Double], Int, Bool) -> Void) {
    self.report = report
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
  }
  private func sample(_ touches: Set<UITouch>, _ event: UIEvent, down: Bool) {
    let now = CACurrentMediaTime()
    var ages: [Double] = []
    var predicted = 0
    for touch in touches where touch.type == .pencil {
      for sample in event.coalescedTouches(for: touch) ?? [touch] { ages.append((now - sample.timestamp) * 1000) }
      predicted += event.predictedTouches(for: touch)?.count ?? 0
    }
    report(ages, predicted, down)
  }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { sample(touches, event, down: true) }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { sample(touches, event, down: true) }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { sample(touches, event, down: false); state = .failed }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { report([], 0, false); state = .failed }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif
