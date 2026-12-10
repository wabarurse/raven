import Foundation

/// One undoable change of a page's strokes, made of the edits the store applies: what the lasso's move, resize, rotate, delete, cut,
/// paste and duplicate are. `apply` does it (the first time and on redo), `revert` applies the inverses in reverse order, which
/// restores the exact strokes (ids, nodes, colours) at their exact places of the z-order, on every page it touched.
///
/// An edit applies only to the list it was made for; commands are used in stack order, so each meets the page as it left it.
public class StrokeEditCommand: RenamableCommand {
  public struct Step: Equatable {
    public let page: PageID
    public let edit: StrokeEdit

    public init(page: PageID, edit: StrokeEdit) {
      self.page = page
      self.edit = edit
    }
  }

  public let name: String
  public let steps: [Step]

  public init(name: String, steps: [Step]) {
    self.name = name
    self.steps = steps
  }

  public func apply(in context: CommandContext) {
    for step in steps { context.store.apply(step.edit, on: step.page) }
  }

  public func revert(in context: CommandContext) {
    for step in steps.reversed() { context.store.apply(step.edit.inverse, on: step.page) }
  }

  /// The same edit under another name, of the same kind of command (the lasso's actions name one edit "move", "resize", "cut"...).
  public func renamed(to name: String) -> Command {
    if self is DeleteCommand { return DeleteCommand(name: name, steps: steps) }
    if self is PasteCommand { return PasteCommand(name: name, steps: steps) }
    return TransformCommand(name: name, steps: steps)
  }
}

/// A selection moved, resized or rotated: ONE edit (per page) however many strokes it holds. The strokes are replaced by their moved
/// versions (same ids) at the top of the target page.
public final class TransformCommand: StrokeEditCommand {}

/// Strokes taken off a page (delete, and the removal half of cut).
public final class DeleteCommand: StrokeEditCommand {}

/// Strokes put on a page (paste, duplicate).
public final class PasteCommand: StrokeEditCommand {}

/// Several commands that are one undo step (a selection that holds more than one kind of item). Applied in order, reverted in reverse.
public final class CompositeCommand: Command {
  public let name: String
  public let children: [Command]

  public init(name: String, children: [Command]) {
    self.name = name
    self.children = children
  }

  public func apply(in context: CommandContext) { for child in children { child.apply(in: context) } }
  public func revert(in context: CommandContext) { for child in children.reversed() { child.revert(in: context) } }
}
