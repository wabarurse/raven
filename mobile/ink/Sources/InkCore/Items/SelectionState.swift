import Foundation

/// What is selected: sets of page items (strokes today, images later) on ONE page. The lasso loop belongs to the page it started on,
/// so a selection never spans pages; a move onto another page makes a selection on that one.
///
/// The selection IS an area: `outline`, the closed polygon the user drew (its last point joined to the first by a straight line),
/// in the page's units. A selection that was not drawn (a paste, a duplicate) has the rectangle round its items as its outline.
public final class Selection {
  public let page: PageID
  public let sets: [PageItemSet]
  /// The box that holds every set, in the page's units.
  public let bounds: Rect
  /// The selected area's closed polygon, in the page's units.
  public let outline: [Vec2]
  /// The outline's bounding box: what the resize handles sit on, what the menu is placed by and what a screenshot captures.
  public let area: Rect

  public init?(page: PageID, sets: [PageItemSet], outline: [Vec2]? = nil) {
    let sets = sets.filter { $0.count > 0 }
    guard !sets.isEmpty else { return nil }
    self.page = page
    self.sets = sets
    var box = sets[0].bounds
    for s in sets.dropFirst() { box = box.union(s.bounds) }
    bounds = box
    if let outline, outline.count >= 3, let area = LassoOutline.bounds(of: outline), area.width > 0 || area.height > 0 {
      self.outline = outline
      self.area = area
    } else {
      self.outline = LassoOutline.rectangle(box)
      self.area = box
    }
  }

  public var count: Int { sets.reduce(0) { $0 + $1.count } }
  /// The smallest factor a resize may scale the whole selection by: the most restrictive of its sets (at most 1).
  public var smallestScale: Double { sets.map { $0.smallestScale }.max() ?? 1 }
  public var strokeSets: [StrokeSet] { sets.compactMap { $0 as? StrokeSet } }
  public var imageSets: [ImageSet] { sets.compactMap { $0 as? ImageSet } }
  /// The images the selection holds.
  public var imageCount: Int { imageSets.reduce(0) { $0 + $1.count } }
  /// Instances the selection layer draws for it.
  public var segmentCount: Int { strokeSets.reduce(0) { $0 + $1.segmentCount } }
}

public protocol SelectionObserver: AnyObject {
  func selectionDidChange(_ state: SelectionState)
}

/// The selection as everyone who shows it sees it: the tool changes it, the renderer draws it, the menu and the HUD follow it. An
/// observable value holder (the same shape as `ToolCursor`): it holds no rule and does no work.
///
/// A selection is **shown in place** (the items stay in the page, its outline and corner handles are drawn over them) until the user starts to move
/// it; from then it is **lifted**: its items are hidden from their page (each kind's own draw list) and drawn by that kind's lifted layer with `transform`,
/// on the page under its middle (`targetPage`, shifted by `targetOffset`, the source page's origin minus the target's). Nothing is
/// committed while it is lifted; the drop commits it (`SelectionController`) and hands the state a new, shown-in-place selection.
public final class SelectionState {
  public private(set) var selection: Selection?
  public private(set) var isLifted = false
  /// Of the source page's units: what the lifted selection is drawn with.
  public private(set) var transform = Similarity2D.identity
  public private(set) var targetPage: PageID?
  public private(set) var targetOffset = Vec2.zero
  /// The options menu is up (a tap inside the selected area shows it, a second tap, a tap outside or any change of the selection hides it).
  public private(set) var menuVisible = false
  /// A picture being cropped (its window is dragged; nothing is committed until Done).
  public private(set) var cropSession: CropSession?
  /// A place on the notebook where "paste" is on offer (a tap on empty paper while the clipboard has ink).
  public private(set) var pasteOffer: Vec2?
  /// Counts selections made (any change of what is selected).
  public private(set) var revision = 0
  /// Counts the times the SET of strokes the layer would draw changed (a loop, a tap, a paste), not their places: a drop keeps the layer's
  /// instances and carries the move in `layerBase`, so the frame after a drop builds nothing.
  public private(set) var layerRevision = 0
  /// What the layer's instances must be moved by to be the selected strokes as they are now (the identity for a new selection, the moves
  /// of the drops since otherwise), in the units of the page the selection is on.
  public private(set) var layerBase = Similarity2D.identity
  /// Counts changes of what is hidden (page draw lists follow it, a set comparison per frame would be O(strokes)).
  public private(set) var hiddenRevision = 0
  /// What the lift hides from its page, per kind of item (the raw ids of the items of each kind; each kind's layer reads its own).
  public private(set) var hiddenItems: [PageItemKind: Set<UInt64>] = [:]
  public private(set) var hiddenPage: PageID?
  public let observers = ObserverList<SelectionObserver>()

  public init() {}

  public var isEmpty: Bool { selection == nil }

  /// The strokes the selection layer draws, in z-order (bottom first).
  public var layerStrokes: [Stroke] { selection?.strokeSets.flatMap { $0.strokes } ?? [] }

  /// The items of `kind` that the page `page` leaves out of what it draws now (raw ids; the kind's layer knows its own id type).
  public func hidden(_ kind: PageItemKind, on page: PageID) -> Set<UInt64> { hiddenPage == page ? hiddenItems[kind] ?? [] : [] }

  /// The strokes the page leaves out of its draw list now.
  public func hidden(on page: PageID) -> Set<StrokeID> { Set(hidden(.strokes, on: page).map { StrokeID($0) }) }

  // MARK: Changes (the controller and the tool make them)

  /// A new selection, shown in place. Drops any lift.
  public func select(_ new: Selection?) {
    unhide()
    selection = new
    isLifted = false
    transform = .identity
    targetPage = nil
    targetOffset = .zero
    pasteOffer = nil
    menuVisible = false
    revision += 1
    layerRevision += 1
    layerBase = .identity
    notify()
  }

  public func startCrop(_ session: CropSession) {
    cropSession = session
    menuVisible = false
    notify()
  }

  public func setCrop(_ crop: CropRect) {
    guard let cropSession else { return }
    let before = cropSession.working
    cropSession.set(crop)
    if cropSession.working != before { notify() }
  }

  public func endCrop() {
    guard cropSession != nil else { return }
    cropSession = nil
    notify()
  }

  /// The selection leaves its page's draw list for the selection layer (same pixels: the layer draws it with the identity).
  public func lift() {
    guard let selection, !isLifted else { return }
    isLifted = true
    hiddenPage = selection.page
    var hidden: [PageItemKind: Set<UInt64>] = [:]
    for set in selection.sets { hidden[set.kind, default: []].formUnion(set.rawIDs) }
    hiddenItems = hidden
    hiddenRevision += 1
    notify()
  }

  /// The lifted selection is drawn with `transform` on `target`.
  public func move(to transform: Similarity2D, target: PageID, offset: Vec2) {
    guard isLifted else { return }
    self.transform = transform
    targetPage = target
    targetOffset = offset
    notify()
  }

  /// The drop is committed: the lifted selection is the page's again (its strokes are in the store as moved) and `replacement` is
  /// what is selected now, shown in place.
  /// `moved` is what the drop did to the strokes (page units of the source page, then the shift to the target's): the layer's instances,
  /// built for the old places, stay and are drawn with it, so nothing is built in the frame after the drop.
  public func drop(replacing replacement: Selection?, carrying moved: Similarity2D) {
    let base = layerBase.then(moved)
    let keep = layerRevision
    select(replacement)
    if replacement != nil {
      layerRevision = keep
      layerBase = base
    }
  }

  /// Shows or hides the options menu (only a selection has one).
  public func setMenuVisible(_ visible: Bool) {
    let new = visible && selection != nil
    guard menuVisible != new else { return }
    menuVisible = new
    notify()
  }

  public func offerPaste(at point: Vec2?) {
    guard pasteOffer != point else { return }
    pasteOffer = point
    notify()
  }

  private func unhide() {
    guard !hiddenItems.isEmpty || hiddenPage != nil else { return }
    hiddenItems = [:]
    hiddenPage = nil
    hiddenRevision += 1
  }

  private func notify() { observers.notify { $0.selectionDidChange(self) } }
}

/// The lasso's numbers for the HUD and the test readout.
public struct SelectionSnapshot: Equatable {
  public var selected: Int
  /// How many of the selected items are images.
  public var images = 0
  public var layerInstances: Int
  /// Page units of the page the selection is on, and that page's top-left in the notebook (so a test can find the box on the glass).
  public var box: Rect?
  public var boxOrigin: Vec2
  public var lifted: Bool
  /// Milliseconds: the last loop's selection, the last lift (hiding + layer), the last drop (the transform edit through the store and
  /// the command stack), and the CPU of one drag step (mean and worst since the drag began).
  public var selectMs: Double
  public var liftMs: Double
  public var dropMs: Double
  public var dragMs: Double
  public var dragWorstMs: Double
  public var drops: Int
  public var candidates: Int

  public static let empty = SelectionSnapshot(
    selected: 0, images: 0, layerInstances: 0, box: nil, boxOrigin: .zero, lifted: false, selectMs: 0, liftMs: 0, dropMs: 0, dragMs: 0, dragWorstMs: 0, drops: 0,
    candidates: 0)
}

/// Collects them (main thread).
public final class SelectionStatistics {
  public private(set) var selectMs = 0.0
  public private(set) var liftMs = 0.0
  public private(set) var dropMs = 0.0
  public private(set) var dragMs = 0.0
  public private(set) var dragWorstMs = 0.0
  public private(set) var drops = 0
  public private(set) var candidates = 0
  private var dragTotal = 0.0
  private var dragSteps = 0

  public init() {}

  public func recordSelect(ms: Double, candidates: Int) {
    selectMs = ms
    self.candidates = candidates
  }

  public func recordLift(ms: Double) { liftMs = ms; dragTotal = 0; dragSteps = 0; dragMs = 0; dragWorstMs = 0 }

  public func recordDragStep(ms: Double) {
    dragTotal += ms
    dragSteps += 1
    dragMs = dragTotal / Double(dragSteps)
    dragWorstMs = max(dragWorstMs, ms)
  }

  public func recordDrop(ms: Double) {
    dropMs = ms
    drops += 1
  }

  public func snapshot(of state: SelectionState, layout: NotebookLayout) -> SelectionSnapshot {
    let origin = state.selection.flatMap { s in layout.frames.first { $0.id == s.page }?.rect.origin } ?? .zero
    return SelectionSnapshot(
      selected: state.selection?.count ?? 0, images: state.selection?.imageCount ?? 0, layerInstances: state.isLifted ? (state.selection?.segmentCount ?? 0) + (state.selection?.imageCount ?? 0) : 0, box: state.selection?.area, boxOrigin: origin,
      lifted: state.isLifted, selectMs: selectMs, liftMs: liftMs, dropMs: dropMs, dragMs: dragMs, dragWorstMs: dragWorstMs, drops: drops, candidates: candidates)
  }
}
