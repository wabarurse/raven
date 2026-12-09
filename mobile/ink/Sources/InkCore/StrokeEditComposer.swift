import Foundation

/// Folds the edits one gesture makes to one page, frame after frame, into the single edit that takes the page from before the
/// gesture to after it: what undo applies (its inverse) and redo applies, once, whatever the number of frames.
///
/// An eraser gesture changes the page in every frame it touches ink (the ink must vanish in that frame), so it makes hundreds
/// of edits; undoing them one by one costs a memory move of the page's list each (14 ms for a 4 s gesture on 10 000 strokes on
/// a Mac, three times that on an A12X) and pushes the GPU mirror past its journal into a rebuild. Folded, an undo is one pass.
///
/// How. A stroke that leaves the page and was not made by the gesture is an **original**: it goes back on undo. A stroke the
/// gesture made that is still on the page is a **survivor**: it goes on undo. Every other stroke is untouched and keeps its z
/// key; originals keep the key they had (recorded before they left), and pieces are given keys inside the gap the stroke they
/// replace had. So, sorted by key, originals and survivors fall into runs between untouched strokes, and each run is one change
/// (its originals were there before the gesture, its survivors are there now) at the run's place in the list before the gesture,
/// found by binary search over the page's keys. Cost O(t log n) for t strokes touched.
///
/// If the page's keys were renumbered during the gesture (a gap ran out), keys from before do not compare with keys after and
/// `composed` returns nil: the caller keeps the edits one by one. The result is also checked against the page (`fits`), so a
/// wrong fold can never be applied; the caller falls back the same way.
public final class StrokeEditComposer {
  public let page: PageID
  private let renumbersAtStart: Int
  private var originals: [StrokeID: (stroke: Stroke, key: Int64)] = [:]
  private var made: Set<StrokeID> = []
  /// A stroke left the page whose key was never taken: the fold would lose it, so there is none.
  private var incomplete = false

  init(page: PageStrokes) {
    self.page = page.pageID
    renumbersAtStart = page.renumberCount
  }

  /// Call just before strokes `ids` may leave the page: remembers the z key of each that the gesture did not make.
  func willRemove(_ ids: [StrokeID], from page: PageStrokes) {
    for id in ids where !made.contains(id) && originals[id] == nil {
      if let key = page.key(of: id), let stroke = page.stroke(id) { originals[id] = (stroke, key) }
    }
  }

  /// Call with each edit the gesture applied (after `willRemove` for the strokes it took out).
  func record(_ edit: StrokeEdit) {
    for change in edit.changes {
      // A piece the gesture made and now takes out again was never on the page before it: it is simply forgotten. Any other
      // stroke taken out is an original, keyed by `willRemove`.
      for stroke in change.removed where made.remove(stroke.id) == nil && originals[stroke.id] == nil { incomplete = true }
      for stroke in change.inserted { made.insert(stroke.id) }
    }
  }

  /// The one edit from the page before the gesture to the page now, or nil if it cannot be folded (see the type's note).
  func composed(on page: PageStrokes) -> StrokeEdit? {
    guard !incomplete, page.renumberCount == renumbersAtStart else { return nil }
    struct Item { var key: Int64; var original: Stroke?; var survivor: Stroke? }
    var items: [Item] = []
    items.reserveCapacity(originals.count + made.count)
    for (_, o) in originals { items.append(Item(key: o.key, original: o.stroke, survivor: nil)) }
    for id in made {
      guard let key = page.key(of: id), let stroke = page.stroke(id) else { return nil }
      items.append(Item(key: key, original: nil, survivor: stroke))
    }
    if items.isEmpty { return StrokeEdit(changes: []) }
    // Equal keys (a piece may take the very key of the stroke it replaced): the original first, so that counting the
    // survivors below a key never counts one whose key is not below it.
    items.sort { $0.key != $1.key ? $0.key < $1.key : ($0.original != nil && $1.original == nil) }
    var changes: [StrokeEdit.Change] = []
    var survivorsBefore = 0, originalsBefore = 0
    var lastUntouched = -1
    for item in items {
      // Strokes on the page now with a smaller key: the untouched ones and the survivors already counted.
      let untouchedBefore = page.countOfKeys(below: item.key) - survivorsBefore
      if untouchedBefore != lastUntouched || changes.isEmpty {
        changes.append(.init(index: untouchedBefore + originalsBefore, removed: [], inserted: []))
        lastUntouched = untouchedBefore
      }
      if let o = item.original {
        changes[changes.count - 1].removed.append(o)
        originalsBefore += 1
      } else if let s = item.survivor {
        changes[changes.count - 1].inserted.append(s)
        survivorsBefore += 1
      }
    }
    let edit = StrokeEdit(changes: changes)
    return edit.inverse.fits(page.strokes) ? edit : nil
  }
}
