import Foundation

/// One eraser gesture, touch-down to lift, as one undo step. The gesture changed the page as it went (the ink had to vanish in the
/// frame the eraser passed it), so the first `apply` does nothing. `steps` are normally one edit per page, the gesture's
/// frame-by-frame edits folded by `StrokeEditComposer`; undo applies their inverses in reverse order, which restores the exact
/// strokes (ids, nodes, colours) at their places of the z-order, and redo applies them again, in order.
///
/// Cost: one `StrokeStore.apply` per step: one pass over each page touched, however long the gesture was (a page whose edits
/// could not be folded keeps them one by one, one memory move of its list each).
public final class EraseCommand: Command {
  public struct Step: Equatable {
    public let page: PageID
    public let edit: StrokeEdit
  }

  public let name = "erase"
  public private(set) var steps: [Step]
  private var applied = true

  public init(steps: [Step]) { self.steps = steps }

  public var isEmpty: Bool { steps.isEmpty }
  public var strokesRemoved: Int { steps.reduce(0) { $0 + $1.edit.removedCount } }

  public func apply(in context: CommandContext) {
    guard !applied else { return }
    for step in steps { context.store.apply(step.edit, on: step.page) }
    applied = true
  }

  public func revert(in context: CommandContext) {
    for step in steps.reversed() { context.store.apply(step.edit.inverse, on: step.page) }
    applied = false
  }
}
