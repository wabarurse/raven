import Foundation

/// One atomic change of a page's image list, as data: which images went out and which came in at their place (z-order is list order,
/// later is on top; images are always under the page's strokes, whatever their order among themselves). Like `StrokeEdit`, every edit has
/// an `inverse` that restores the exact images at the exact places, and `changes` are ascending and never touch.
public struct ImageEdit: Equatable {
  public struct Change: Equatable {
    public var index: Int
    public var removed: [ImageItem]
    public var inserted: [ImageItem]

    public init(index: Int, removed: [ImageItem], inserted: [ImageItem]) {
      self.index = index
      self.removed = removed
      self.inserted = inserted
    }

    var end: Int { index + removed.count }
  }

  public private(set) var changes: [Change]

  public init(changes: [Change]) {
    let sorted = changes.filter { !$0.removed.isEmpty || !$0.inserted.isEmpty }.sorted { $0.index < $1.index }
    var merged: [Change] = []
    for change in sorted {
      if merged.last?.end == change.index {
        merged[merged.count - 1].removed += change.removed
        merged[merged.count - 1].inserted += change.inserted
      } else {
        merged.append(change)
      }
    }
    self.changes = merged
  }

  public var isEmpty: Bool { changes.isEmpty }
  public var removedIDs: [ImageID] { changes.flatMap { $0.removed.map { $0.id } } }
  public var insertedIDs: [ImageID] { changes.flatMap { $0.inserted.map { $0.id } } }
  public var removedCount: Int { changes.reduce(0) { $0 + $1.removed.count } }
  public var insertedCount: Int { changes.reduce(0) { $0 + $1.inserted.count } }

  public var inverse: ImageEdit {
    var shift = 0
    var out: [Change] = []
    for c in changes {
      out.append(Change(index: c.index + shift, removed: c.inserted, inserted: c.removed))
      shift += c.inserted.count - c.removed.count
    }
    return ImageEdit(changes: out)
  }

  /// Whether the edit applies to `list`: every change inside it and its removed images exactly the ones there.
  public func fits(_ list: [ImageItem]) -> Bool {
    var floor = 0
    for c in changes {
      guard c.index >= floor, c.end <= list.count else { return false }
      for (offset, image) in c.removed.enumerated() where list[c.index + offset].id != image.id { return false }
      floor = c.end
    }
    return true
  }

  /// The list after the edit, or nil when it does not fit.
  public func applied(to list: [ImageItem]) -> [ImageItem]? {
    guard fits(list) else { return nil }
    var out: [ImageItem] = []
    out.reserveCapacity(list.count + insertedCount - removedCount)
    var at = 0
    for c in changes {
      out += list[at..<c.index]
      out += c.inserted
      at = c.end
    }
    out += list[at...]
    return out
  }

  /// The edit that takes `ids` off a list (nothing when none is there).
  public static func removing(_ ids: Set<ImageID>, from list: [ImageItem]) -> ImageEdit {
    ImageEdit(changes: list.enumerated().filter { ids.contains($0.element.id) }.map { Change(index: $0.offset, removed: [$0.element], inserted: []) })
  }

  /// The edit that puts `images` at the top of a list of `count`.
  public static func appending(_ images: [ImageItem], toListOf count: Int) -> ImageEdit {
    ImageEdit(changes: [Change(index: count, removed: [], inserted: images)])
  }
}

/// A command that can be given another name (the lasso's actions name the same edit "move", "resize", "paste", "duplicate"...).
public protocol RenamableCommand: Command {
  func renamed(to name: String) -> Command
}

/// One undoable change of the images of some pages: the image kind's counterpart of `StrokeEditCommand`. `apply` does it (first time and
/// on redo), `revert` applies the inverses in reverse order.
public class ImageEditCommand: RenamableCommand {
  public struct Step: Equatable {
    public let page: PageID
    public let edit: ImageEdit

    public init(page: PageID, edit: ImageEdit) {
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
    for step in steps { context.content.images.apply(step.edit, on: step.page) }
  }

  public func revert(in context: CommandContext) {
    for step in steps.reversed() { context.content.images.apply(step.edit.inverse, on: step.page) }
  }

  public func renamed(to name: String) -> Command { ImageEditCommand(name: name, steps: steps) }
}
