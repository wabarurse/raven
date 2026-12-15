import Foundation

/// One atomic change of a page's stroke list, as data: which strokes went out and which came in at their place.
/// It is what the store applies, what a renderer mirrors (the page's edit journal) and what undo keeps: every edit has an
/// `inverse`, which restores the exact strokes (ids, nodes, colours) at the exact places of the z-order.
///
/// Every `Change` names a run of `removed` strokes starting at position `index` of the list as it was BEFORE the edit,
/// and the `inserted` strokes that take their place (z-order is list order, later is on top). Changes are ascending and
/// never touch (`init` merges neighbours), so each is independent of the others and one pass over the list applies them all.
///   - a splice (the eraser cutting a stroke): removed [original], inserted [fragments]
///   - an insert at an index: removed [], inserted [strokes]
///   - a removal: removed [strokes], inserted []
///   - a replacement or a transform: removed [old], inserted [new] with the same id
public struct StrokeEdit: Equatable {
  public struct Change: Equatable {
    public var index: Int
    public var removed: [Stroke]
    public var inserted: [Stroke]

    public init(index: Int, removed: [Stroke], inserted: [Stroke]) {
      self.index = index
      self.removed = removed
      self.inserted = inserted
    }

    var end: Int { index + removed.count }
  }

  public private(set) var changes: [Change]

  /// Sorts by position and merges changes that touch (or overlap in position: the later one is dropped as invalid by `fits`).
  public init(changes: [Change]) {
    let sorted = changes.filter { !$0.removed.isEmpty || !$0.inserted.isEmpty }.sorted { $0.index < $1.index }
    var merged: [Change] = []
    merged.reserveCapacity(sorted.count)
    for change in sorted {
      if merged.last?.end == change.index {
        // In place: a copy of the last change would copy its arrays at every append (copy on write), O(n²) over a run of n
        // touching changes (a lasso drop of a whole page: 10 000 one-stroke removals in a row cost 350 ms).
        merged[merged.count - 1].removed += change.removed
        merged[merged.count - 1].inserted += change.inserted
      } else {
        merged.append(change)
      }
    }
    self.changes = merged
  }

  public var isEmpty: Bool { changes.isEmpty }
  public var removedCount: Int { changes.reduce(0) { $0 + $1.removed.count } }
  public var insertedCount: Int { changes.reduce(0) { $0 + $1.inserted.count } }
  /// The ids that go out and come in (what an observer that tracks strokes by id needs).
  public var removedIDs: [StrokeID] { changes.flatMap { $0.removed.map { $0.id } } }
  public var insertedIDs: [StrokeID] { changes.flatMap { $0.inserted.map { $0.id } } }

  /// Takes this edit back: the same places, seen from the list after it. `edit.inverse.inverse == edit`.
  public var inverse: StrokeEdit {
    var shift = 0
    var out: [Change] = []
    out.reserveCapacity(changes.count)
    for c in changes {
      out.append(Change(index: c.index + shift, removed: c.inserted, inserted: c.removed))
      shift += c.inserted.count - c.removed.count
    }
    return StrokeEdit(changes: out)
  }

  /// Whether the edit applies to `strokes`: every change inside the list and its removed strokes exactly the ones there.
  public func fits(_ strokes: [Stroke]) -> Bool {
    var floor = 0
    for c in changes {
      guard c.index >= floor, c.end <= strokes.count else { return false }
      for (offset, stroke) in c.removed.enumerated() where strokes[c.index + offset].id != stroke.id { return false }
      floor = c.end
    }
    return true
  }
}

/// A stroke to be replaced by its pieces, in its place in the z-order (what the eraser asks the store for).
public struct StrokeSplice: Equatable {
  public var id: StrokeID
  /// The pieces, in the order they take its place: none removes the stroke.
  public var fragments: [Stroke]

  public init(id: StrokeID, fragments: [Stroke]) {
    self.id = id
    self.fragments = fragments
  }
}
