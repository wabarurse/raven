#if canImport(UIKit)
import UIKit
import InkCore

/// The performance HUD: only what matters, small and translucent, bottom right (away from the tool rows), never touchable. Frames per second with the
/// worst frame, the pen's touch-to-glass latency while there is any, and the app's memory. A timer refreshes it a few times a second while it is on (it
/// costs nothing hidden); the header's gauge button turns it on and off.
final class DebugHUDView: UIView {
  private let label = UILabel()
  private var insets = UIEdgeInsets.zero
  private var container = CGRect.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    isHidden = true
    backgroundColor = UIColor(white: 0, alpha: 0.45)
    layer.cornerRadius = 8
    label.numberOfLines = 0
    label.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
    label.textColor = UIColor(white: 1, alpha: 0.82)
    label.accessibilityIdentifier = "ink-hud"
    addSubview(label)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// Keeps the HUD in the bottom-right corner of `bounds`, inside the safe area.
  func anchor(in bounds: CGRect, insets: UIEdgeInsets) {
    container = bounds
    self.insets = insets
    place()
  }

  private func place() {
    frame.origin = CGPoint(x: container.maxX - frame.width - 12 - insets.right, y: container.maxY - frame.height - 14 - max(insets.bottom, 8))
  }

  func update(_ d: DiagnosticsSnapshot, pageNumber: Int, touches t: TouchArbiterStatistics = TouchArbiterStatistics(), palmRadii: (Double, Double) = (0, 0)) {
    let f = d.frame
    var lines: [String] = []
    lines.append(f.fps > 0
      ? String(format: "%.0f fps   worst %.1f ms", f.fps, f.worstIntervalMs)
      : String(format: "idle   worst %.1f ms", f.maxIntervalMs))
    let latency = d.pen.meanTouchToPresentMs
    if latency > 0 { lines.append(String(format: "ink %.0f ms", latency)) }
    lines.append(String(format: "%.0f MB", Double(d.content.footprintBytes) / 1_048_576))
    label.text = lines.joined(separator: "\n")
    let size = label.sizeThatFits(CGSize(width: 220, height: 80))
    label.frame = CGRect(x: 8, y: 5, width: size.width, height: size.height)
    frame.size = CGSize(width: size.width + 16, height: size.height + 10)
    place()
  }
}
#endif
