#if canImport(UIKit)
import UIKit
import InkCore

/// The debug HUD: fps, worst frame, dropped frames, zoom and camera centre. Refreshed a few times
/// a second by a timer that only runs while the HUD is visible (it costs nothing hidden).
final class DebugHUDView: UIView {
  private let label = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isHidden = true
    backgroundColor = UIColor(white: 0, alpha: 0.6)
    layer.cornerRadius = 8
    label.numberOfLines = 0
    label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    label.textColor = UIColor(white: 0.92, alpha: 1)
    label.accessibilityIdentifier = "ink-hud"
    addSubview(label)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  func update(_ d: DiagnosticsSnapshot, pageNumber: Int) {
    let f = d.frame
    let moving = f.fps > 0
    let line1 = moving
      ? String(format: "%3.0f fps  worst %.1f ms  work %.1f ms  dropped ", f.fps, f.worstIntervalMs, f.worstWorkMs) + "\(f.dropped)"
      : String(format: "idle  (last run: worst %.1f ms, work %.1f ms, dropped ", f.maxIntervalMs, f.maxWorkMs) + "\(f.dropped))"
    let line2 = String(format: "zoom %.3f (fit %.3f)  centre %.1f, %.1f", d.camera.zoom, d.limits.fitZoom, d.camera.centre.x, d.camera.centre.y)
    let line3 = "page \(pageNumber)/\(d.pageCount)  \(d.phase.rawValue)"
    label.text = [line1, line2, line3].joined(separator: "\n")
    let size = label.sizeThatFits(CGSize(width: 480, height: 200))
    label.frame = CGRect(x: 8, y: 6, width: size.width, height: size.height)
    frame.size = CGSize(width: size.width + 16, height: size.height + 12)
  }
}
#endif
