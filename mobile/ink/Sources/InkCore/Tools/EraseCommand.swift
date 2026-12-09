import Foundation

/// One eraser gesture, touch-down to lift, as one undo step: the edits it made, page by page, in the order it made them. The
/// gesture changed the page as it went (the ink had to vanish in the frame the eraser passed it), so the first `apply` does
/// nothing; undo takes the edits back in reverse order, each by its inverse, which restores the exact strokes (ids, nodes, colours)
/// at their places of the z-order; redo applies them again, in order.
///
/// Cost: one `StrokeStore.apply` per edit, an edit being one frame's erasing; a gesture of a few seconds is a few hundred of them
/// (the store applies each in time proportional to the strokes it touched plus a memory move of the page's list).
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
