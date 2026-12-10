#if canImport(UIKit)
import UIKit
import InkCore

/// The page-template picker: a small round button whose menu lists ravenh's templates (blank
/// light, grid light, blank dark, grid dark; lined is drawn but not offered, as in ravenh), the
/// current page's marked.
/// Choosing one calls `onPick`; the owner of the button decides what that changes.
final class TemplatePickerButton: UIButton {
  var onPick: ((PageTemplate) -> Void)?
  /// The template the menu marks (the current page's).
  private(set) var shown: PageTemplate?

  override init(frame: CGRect) {
    super.init(frame: frame)
    var configuration = UIButton.Configuration.filled()
    configuration.image = UIImage(systemName: "square.grid.3x3")
    configuration.cornerStyle = .capsule
    configuration.baseBackgroundColor = UIColor(white: 0, alpha: 0.55)
    configuration.baseForegroundColor = UIColor(white: 1, alpha: 0.85)
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
    self.configuration = configuration
    showsMenuAsPrimaryAction = true
    accessibilityIdentifier = "template-picker"
    accessibilityLabel = "page template"
    setShown(nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// Marks `template` in the menu (nil: none). A menu is rebuilt only when this changes.
  func setShown(_ template: PageTemplate?) {
    guard template != shown || menu == nil else { return }
    shown = template
    menu = UIMenu(children: PageTemplate.picker.map { option in
      UIAction(title: option.label, image: UIImage(systemName: Self.symbol(for: option.pattern)), state: option == template ? .on : .off) { [weak self] _ in
        self?.onPick?(option)
      }
    })
  }

  private static func symbol(for pattern: PageTemplate.Pattern) -> String {
    switch pattern {
    case .blank: return "square"
    case .grid: return "square.grid.3x3"
    case .lined: return "line.3.horizontal"
    }
  }
}
#endif
