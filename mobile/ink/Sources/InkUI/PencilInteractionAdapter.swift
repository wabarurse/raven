#if canImport(UIKit)
import UIKit
import InkCore

/// The Apple Pencil's own buttons, translated for the tool controller (an Adapter: UIKit's delegate on one side, `PencilShortcut`
/// on the other, so the rule itself is tested without UIKit in `ToolController.perform`).
///
/// The double tap follows the system's preferred action (Settings > Apple Pencil): switch to the eraser (and back on the next
/// tap), or to the previous tool; the actions that open palettes are the system's, not this app's. The squeeze of a Pencil Pro
/// (iOS 17.5 and later) does the same with its own preferred action. `pencilInteractionDidTap` is deprecated from iOS 17.5 but is
/// still delivered while `pencilInteraction(_:didReceiveTap:)` is not implemented.
final class PencilInteractionAdapter: NSObject, UIPencilInteractionDelegate {
  private let tools: ToolController

  init(tools: ToolController) { self.tools = tools }

  /// Attaches a Pencil interaction to `view`.
  func install(on view: UIView) {
    let interaction = UIPencilInteraction()
    interaction.delegate = self
    view.addInteraction(interaction)
  }

  func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
    tools.perform(Self.shortcut(for: UIPencilInteraction.preferredTapAction))
  }

  @available(iOS 17.5, *)
  func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
    guard squeeze.phase == .ended else { return }
    tools.perform(Self.shortcut(for: UIPencilInteraction.preferredSqueezeAction))
  }

  static func shortcut(for action: UIPencilPreferredAction) -> PencilShortcut {
    switch action {
    case .switchEraser: return .switchEraser
    case .switchPrevious: return .switchPrevious
    default: return .ignore
    }
  }
}
#endif
