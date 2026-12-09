import Foundation

/// What a command may change: today the strokes; the document and a selection join when a command needs them.
public struct CommandContext {
  public let store: StrokeStore

  public init(store: StrokeStore) { self.store = store }
}

/// One undoable change. `apply` does it (the first time and on redo), `revert` takes it back exactly.
/// Commands carry what they need to be inverted (the stroke an erase removed, the transform a move applied),
/// so the stack never looks at the model: the pen's `AddStrokeCommand` is the first, `EraseCommand` and
/// `TransformCommand` (steps 4 and 5) are two more conformers.
public protocol Command {
  var name: String { get }
  func apply(in context: CommandContext)
  func revert(in context: CommandContext)
}

public protocol CommandStackObserver: AnyObject {
  func commandStackDidChange(_ stack: CommandStack)
}

/// The undo and redo stacks. Performing a command clears the redo stack; the undo stack is bounded.
public final class CommandStack {
  private let context: CommandContext
  public let limit: Int
  public let observers = ObserverList<CommandStackObserver>()
  private var undoStack: [Command] = []
  private var redoStack: [Command] = []

  public init(store: StrokeStore, limit: Int = 1000) {
    context = CommandContext(store: store)
    self.limit = max(limit, 1)
  }

  public var canUndo: Bool { !undoStack.isEmpty }
  public var canRedo: Bool { !redoStack.isEmpty }
  public var undoCount: Int { undoStack.count }
  public var redoCount: Int { redoStack.count }
  public var nextUndoName: String? { undoStack.last?.name }
  public var nextRedoName: String? { redoStack.last?.name }

  public func perform(_ command: Command) {
    command.apply(in: context)
    undoStack.append(command)
    if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
    redoStack.removeAll()
    changed()
  }

  @discardableResult
  public func undo() -> Bool {
    guard let command = undoStack.popLast() else { return false }
    command.revert(in: context)
    redoStack.append(command)
    changed()
    return true
  }

  @discardableResult
  public func redo() -> Bool {
    guard let command = redoStack.popLast() else { return false }
    command.apply(in: context)
    undoStack.append(command)
    changed()
    return true
  }

  /// Forgets everything (a different notebook was loaded).
  public func clear() {
    undoStack.removeAll()
    redoStack.removeAll()
    changed()
  }

  private func changed() { observers.notify { $0.commandStackDidChange(self) } }
}

/// A stroke was added to a page. The first time it folds the live stroke into the page (no visible change);
/// on redo it appends the same stroke (same id and nodes) again.
public struct AddStrokeCommand: Command {
  public let stroke: Stroke
  public let page: PageID
  public var name: String { "stroke" }

  public init(stroke: Stroke, page: PageID) {
    self.stroke = stroke
    self.page = page
  }

  public func apply(in context: CommandContext) {
    if context.store.live?.id == stroke.id {
      context.store.commitLive(stroke, to: page)
    } else {
      context.store.append(stroke, to: page)
    }
  }

  public func revert(in context: CommandContext) {
    context.store.remove([stroke.id], from: page)
  }
}
