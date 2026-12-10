#if canImport(UIKit)
import UIKit

/// What the small menu over a selection (or over an empty tap) offers. Lowercase words with an SF Symbol, no emoji.
enum SelectionAction: String, CaseIterable {
  case screenshot, cut, copy, duplicate, delete, paste

  var symbol: String {
    switch self {
    case .screenshot: return "camera.viewfinder"
    case .cut: return "scissors"
    case .copy: return "doc.on.doc"
    case .duplicate: return "plus.square.on.square"
    case .delete: return "trash"
    case .paste: return "doc.on.clipboard"
    }
  }
}

/// The action menu: a row of buttons on a dark capsule, placed by the controller next to the selection box (or at the point of a tap
/// on empty paper, with "paste"). It is hidden while the selection is being dragged, resized or the page is moving and shown again
/// where the box is when everything is still, so it is never a stale overlay on a moving page.
final class SelectionMenuView: UIView {
  var onAction: ((SelectionAction, UIView) -> Void)?
  private let stack = UIStackView()
  private var buttons: [SelectionAction: UIButton] = [:]
  /// The press on a button began while another finger was on the glass.
  private var shared = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = UIColor(white: 0, alpha: 0.72)
    layer.cornerRadius = 14
    stack.axis = .horizontal
    stack.spacing = 2
    stack.alignment = .center
    addSubview(stack)
    isHidden = true
    accessibilityIdentifier = "lasso-menu"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// The buttons shown now (empty hides the menu).
  var actions: [SelectionAction] = [] {
    didSet {
      guard actions != oldValue else { return }
      rebuild(titled: true)
    }
  }

  /// Symbols over lowercase words; symbols alone when the row is wider than the screen (an iPhone in portrait: 435 points of menu on a
  /// 402-point screen cut off "screenshot").
  private func rebuild(titled: Bool) {
    self.titled = titled
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    buttons.removeAll()
    for action in actions {
      var configuration = UIButton.Configuration.plain()
      configuration.title = titled ? action.rawValue : nil
      configuration.image = UIImage(systemName: action.symbol)
      configuration.imagePlacement = .top
      configuration.imagePadding = 3
      configuration.baseForegroundColor = action == .delete ? UIColor(red: 1, green: 0.45, blue: 0.4, alpha: 1) : UIColor(white: 0.92, alpha: 1)
      configuration.contentInsets = titled ? NSDirectionalEdgeInsets(top: 7, leading: 9, bottom: 6, trailing: 9) : NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
      configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { $0.merging(AttributeContainer([.font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)])) }
      let button = UIButton(configuration: configuration)
      button.accessibilityIdentifier = "lasso-\(action.rawValue)"
      button.accessibilityLabel = action.rawValue
      button.addTarget(self, action: #selector(pressed(_:event:)), for: .touchDown)
      button.addTarget(self, action: #selector(tapped(_:event:)), for: .touchUpInside)
      stack.addArrangedSubview(button)
      buttons[action] = button
    }
    let size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    stack.frame = CGRect(origin: CGPoint(x: 6, y: 4), size: size)
    bounds.size = CGSize(width: size.width + 12, height: size.height + 8)
  }

  private var titled = true
  private var fittedWidth: CGFloat = -1
  private var builtActions: [SelectionAction] = []

  func button(for action: SelectionAction) -> UIButton? { buttons[action] }

  /// A button's tap is an action only when it was the one finger on the glass: a finger of a pinch that happens to land on the menu (the
  /// menu sits beside the selection, where a pinch often starts) lifts inside a button as the fingers part, and must not delete or cut.
  @objc private func pressed(_ button: UIButton, event: UIEvent?) {
    shared = (event?.allTouches?.count ?? 1) > 1
  }

  @objc private func tapped(_ button: UIButton, event: UIEvent?) {
    let fingers = event?.allTouches?.filter { $0.phase != .cancelled }.count ?? 1
    defer { shared = false }
    guard !shared, fingers <= 1, let action = buttons.first(where: { $0.value === button })?.key else { return }
    onAction?(action, button)
  }

  /// Puts the menu with its bottom centre at `anchor` (view points), kept inside `container` with a margin.
  func place(above anchor: CGPoint, inside container: CGRect, below fallback: CGPoint? = nil, minimumTop: CGFloat = 76) {
    // Chosen once per set of actions and screen width (this is called at every frame tick: buttons are never rebuilt under a finger).
    if container.width != fittedWidth || builtActions != actions {
      fittedWidth = container.width
      builtActions = actions
      if !titled { rebuild(titled: true) }
      if bounds.width > container.width - 16 { rebuild(titled: false) }
    }
    let size = bounds.size
    var y = anchor.y - size.height - 10
    if y < minimumTop, let fallback { y = fallback.y + 10 }
    y = min(max(y, minimumTop), container.maxY - size.height - 12)
    let x = min(max(anchor.x - size.width / 2, container.minX + 8), container.maxX - size.width - 8)
    frame = CGRect(x: x, y: y, width: size.width, height: size.height)
  }
}
#endif
