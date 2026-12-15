#if canImport(UIKit)
import UIKit

/// The hint revealed under the last page when the notebook is pulled up past its end: "pull up to
/// add page", then "release to add page" once the pull is past the threshold. Moved and faded by
/// the view controller each frame; it never takes touches.
final class PullToAddAffordanceView: UIView {
  private let label = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isHidden = true
    label.font = .systemFont(ofSize: 15, weight: .medium)
    label.textColor = UIColor(white: 0.78, alpha: 1)
    label.textAlignment = .center
    label.accessibilityIdentifier = "ink-pull-label"
    addSubview(label)
    accessibilityIdentifier = "ink-pull-to-add"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// `anchor`: where the bottom edge of the notebook is in view points; the hint sits just under it.
  func show(progress: Double, armed: Bool, below anchor: CGPoint) {
    isHidden = false
    alpha = CGFloat(min(progress * 2, 1))
    let text = armed ? "release to add page" : "pull up to add page"
    if label.text != text {
      label.text = text
      label.sizeToFit()
    }
    label.center = CGPoint(x: anchor.x, y: anchor.y + 38)
  }

  func hide() {
    if !isHidden { isHidden = true }
  }
}
#endif
