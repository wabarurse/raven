import Foundation

/// What the lasso's options menu is for.
public enum SelectionMenuMode: Equatable {
  /// A tap inside a selected area: what can be done with the selection.
  case selection
  /// A tap on empty paper while the clipboard holds ink.
  case paste
}

/// One entry of the options menu. The titles are the system's own words (the menu is Apple's native edit menu, as in ravenh); the app
/// builds a `UIAction` for each, the controller does the work (`SelectionController.perform`), and "take screenshot" is the app's
/// (it needs a view to present the share sheet from).
public enum SelectionMenuItem: String, CaseIterable, Equatable {
  case cut, copy, delete, duplicate, screenshot, deselect, paste, crop, share, ask

  public var title: String {
    switch self {
    case .cut: return "Cut"
    case .copy: return "Copy"
    case .delete: return "Delete"
    case .duplicate: return "Duplicate"
    case .screenshot: return "Take Screenshot"
    case .deselect: return "Deselect"
    case .paste: return "Paste"
    case .crop: return "Crop"
    case .share: return "Share"
    case .ask: return "Ask"
    }
  }

  public var isDestructive: Bool { self == .delete }

  /// The entries of a menu, in the order they are shown. A selection that is exactly one picture has no "Take Screenshot" (it is an image
  /// already): "Share" opens the system share sheet with the picture itself, and "Crop" comes last.
  ///
  /// `asking` puts "Ask" first: the app can question an agent about the selected area (`InkAsk`). Without it (the default) the menu is what it always was.
  public static func items(for mode: SelectionMenuMode, singlePicture: Bool = false, asking: Bool = false) -> [SelectionMenuItem] {
    switch mode {
    case .selection:
      let rest: [SelectionMenuItem] = singlePicture ? [.cut, .copy, .delete, .duplicate, .share, .deselect, .crop] : [.cut, .copy, .delete, .duplicate, .screenshot, .deselect]
      return asking ? [.ask] + rest : rest
    case .paste: return [.paste]
    }
  }

  /// Which menu the state asks for, if any: the selection's while it has the menu up (a tap inside its area), else "paste" where a tap on empty
  /// paper offered it and the clipboard still holds ink. Nothing otherwise; nothing brings a menu up by itself.
  public static func wanted(_ state: SelectionState, clipboardHasInk: Bool) -> SelectionMenuMode? {
    if state.cropSession != nil { return nil }
    if state.selection != nil { return state.menuVisible ? .selection : nil }
    return state.pasteOffer != nil && clipboardHasInk ? .paste : nil
  }
}

extension SelectionController {
  /// Does what a menu entry says to the notebook (each one undoable as one step where it changes the notebook), then the menu is over: its
  /// work done, it is not up for the next tap to find. False when there was nothing to do. "Take screenshot" is the app's: it returns false here.
  @discardableResult
  public func perform(_ item: SelectionMenuItem) -> Bool {
    defer { hideMenu(); state.offerPaste(at: nil) }
    switch item {
    case .cut: return cut()
    case .copy: return copy()
    case .delete: return delete()
    case .duplicate: return duplicate()
    case .deselect: clear(); return true
    case .paste:
      guard let point = state.pasteOffer else { return false }
      return paste(at: point)
    case .screenshot, .share, .ask: return false   // the app's: a picture rendered or shared needs a view to present from
    case .crop: return beginCrop()
    }
  }
}
