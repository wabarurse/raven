#if canImport(UIKit)
import UIKit
import InkCore

/// The lasso's options menu: Apple's native edit menu (`UIEditMenuInteraction`, the floating black bar with the automatic "›" overflow), as
/// ravenh's canvas does it. A tap inside the selected area presents Cut, Copy, Delete, Duplicate, Take Screenshot and Deselect above the
/// area; a tap on empty paper with ink on the clipboard presents Paste. The system owns the buttons: no touch recognizer of the canvas sees a
/// touch on them, and a tap anywhere else dismisses the menu (the lasso tool then reads the same tap: inside the area it hides the menu in its
/// own model, outside it clears the selection).
///
/// This class only presents and dismisses and tells what the user picked; what is up and when is decided by the owner from
/// `SelectionMenuItem.wanted` (`NotebookViewController.updateMenu`).
final class SelectionEditMenu: NSObject, UIEditMenuInteractionDelegate {
  /// The entry the user picked.
  var onPick: ((SelectionMenuItem) -> Void)?
  /// What the menu must not cover (the interaction view's points), by mode: the selected area on the glass. The system then puts the menu
  /// above it, or below it when there is no room above, never over it (a source point alone let it flip down onto the area near the top of the
  /// screen, where a tap meant for the area hit an entry). Nil: the source point (paste).
  var targetRect: ((SelectionMenuMode) -> CGRect?)?
  /// The entries of a menu (a selection that is one picture has Share and Crop): the owner knows the selection.
  var itemsFor: ((SelectionMenuMode) -> [SelectionMenuItem])?
  /// Whether an entry can be picked now (one that cannot is greyed out).
  var isEnabled: (SelectionMenuItem) -> Bool = { _ in true }
  /// The menu is on the screen (or about to be): from the present call to the system's dismissal.
  private(set) var isUp = false
  /// What was asked for last (nil: nothing; the owner compares it with what is wanted now).
  private(set) var mode: SelectionMenuMode?
  /// When the system last took the menu down, `CACurrentMediaTime`.
  private(set) var dismissedAt: CFTimeInterval = 0
  private lazy var interaction = UIEditMenuInteraction(delegate: self)

  func install(on view: UIView) { view.addInteraction(interaction) }

  /// Presents the menu of `mode` with its arrow at `source` (the interaction view's points).
  func present(_ mode: SelectionMenuMode, at source: CGPoint) {
    self.mode = mode
    isUp = true
    dismissedAt = CACurrentMediaTime()
    interaction.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: source))
  }

  /// Takes the menu down (it was not asked for again).
  func dismiss() {
    mode = nil
    if isUp { interaction.dismissMenu() }
    isUp = false
    dismissedAt = CACurrentMediaTime()
  }

  // MARK: UIEditMenuInteractionDelegate

  /// A single flat inline menu: the horizontal bar. The suggested (responder-chain) actions are dropped, so no stock text action appears.
  func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
    guard let mode else { return UIMenu(options: .displayInline, children: []) }
    let actions = (itemsFor?(mode) ?? SelectionMenuItem.items(for: mode)).map { item in
      UIAction(title: item.title, attributes: !isEnabled(item) ? .disabled : item.isDestructive ? .destructive : []) { [weak self] _ in self?.onPick?(item) }
    }
    return UIMenu(options: .displayInline, children: actions)
  }

  func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
    if let mode, let rect = targetRect?(mode), !rect.isNull, !rect.isEmpty { return rect }
    return CGRect(origin: configuration.sourcePoint, size: .zero)
  }

  func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration, animator: UIEditMenuInteractionAnimating) {
    isUp = false
    dismissedAt = CACurrentMediaTime()
  }
}
#endif
