#if canImport(UIKit)
import UIKit
import InkCore

/// The buttons that belong to a selected picture, over the page: an X at its top-left corner (remove it from the page, one undo step) and, while
/// it is being cropped, Cancel and Done at the bottom of the screen. The view passes every touch that is not on a button through to the page.
/// It only places and shows them from the model (`update`); what they do is the owner's (`onRemove`, `onDone`, `onCancel`).
final class PictureChromeView: UIView {
  var onRemove: (() -> Void)?
  var onDone: (() -> Void)?
  var onCancel: (() -> Void)?

  let removeButton = HandleAwareButton(type: .custom)
  let doneButton = UIButton(type: .system)
  let cancelButton = UIButton(type: .system)
  private let cropBar = UIView()
  /// The X's diameter (the touch target is larger).
  private static let xSize: CGFloat = 30
  private static let xTouch: CGFloat = 44

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear

    removeButton.accessibilityIdentifier = "ink-picture-remove"
    removeButton.accessibilityLabel = "Remove picture"
    removeButton.bounds = CGRect(x: 0, y: 0, width: Self.xTouch, height: Self.xTouch)
    let disc = UIView(frame: CGRect(x: (Self.xTouch - Self.xSize) / 2, y: (Self.xTouch - Self.xSize) / 2, width: Self.xSize, height: Self.xSize))
    disc.isUserInteractionEnabled = false
    disc.backgroundColor = UIColor(white: 0.12, alpha: 0.92)
    disc.layer.cornerRadius = Self.xSize / 2
    disc.layer.borderWidth = 1.5
    disc.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
    let mark = UIImageView(image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)))
    mark.tintColor = .white
    mark.contentMode = .center
    mark.frame = disc.bounds
    disc.addSubview(mark)
    removeButton.addSubview(disc)
    removeButton.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
    removeButton.isHidden = true
    addSubview(removeButton)

    cropBar.backgroundColor = UIColor(white: 0.12, alpha: 0.94)
    cropBar.layer.cornerRadius = 22
    cropBar.isHidden = true
    for (button, title, id) in [(cancelButton, "Cancel", "ink-crop-cancel"), (doneButton, "Done", "ink-crop-done")] {
      button.setTitle(title, for: .normal)
      button.titleLabel?.font = .systemFont(ofSize: 17, weight: button === doneButton ? .semibold : .regular)
      button.setTitleColor(.white, for: .normal)
      button.accessibilityIdentifier = id
      cropBar.addSubview(button)
    }
    cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
    doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
    addSubview(cropBar)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  @objc private func removeTapped() { onRemove?() }
  @objc private func doneTapped() { onDone?() }
  @objc private func cancelTapped() { onCancel?() }

  /// A touch that is not on a button is the page's.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self ? nil : hit
  }

  /// Whether `view` is one of this view's buttons or what they hold (a touch there is not the page's).
  func owns(_ view: UIView) -> Bool { view !== self && view.isDescendant(of: self) }

  /// How far (view points, along each axis) the X's middle sits up and left of the top-left resize handle: outside the picture, clear of the
  /// handle's own reach for the most part (the review found the X centred ON the corner took every touch meant for the top-left handle: a resize
  /// started there removed the picture).
  static let xOffset: CGFloat = 30

  /// Places and shows what the model asks for. `handles`: the selection's resize handles on the glass (top-left first), empty for no X.
  func update(handles: [CGPoint], cropping: Bool) {
    if let corner = handles.first, !cropping {
      removeButton.isHidden = false
      // Up and left of the handle, kept on screen.
      let half = Self.xTouch / 2
      let x = min(max(corner.x - Self.xOffset, half + 2), bounds.width - half - 2)
      let y = min(max(corner.y - Self.xOffset, half + 2), bounds.height - half - 2)
      removeButton.center = CGPoint(x: x, y: y)
      // Whatever part of its target still lies within a handle's reach is the handle's (near a screen edge the X is pushed onto it).
      let local = handles.map { convert($0, to: removeButton) }
      removeButton.excluded = local
    } else {
      removeButton.isHidden = true
      removeButton.excluded = []
    }
    cropBar.isHidden = !cropping
    guard cropping else { return }
    let size = CGSize(width: 220, height: 48)
    let insets = safeAreaInsets
    cropBar.frame = CGRect(x: (bounds.width - size.width) / 2, y: bounds.height - insets.bottom - size.height - 24, width: size.width, height: size.height)
    cancelButton.frame = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)
    doneButton.frame = CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)
  }
}

/// A button that gives up the touches within a resize handle's reach (`SelectionGeometry.handleReach`) of `excluded` points (its own
/// coordinates): they fall through to the page, where the lasso takes them as a resize.
final class HandleAwareButton: UIButton {
  var excluded: [CGPoint] = []

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard super.point(inside: point, with: event) else { return false }
    let reach = CGFloat(SelectionGeometry.handleReach)
    return !excluded.contains { hypot($0.x - point.x, $0.y - point.y) <= reach }
  }
}
#endif
