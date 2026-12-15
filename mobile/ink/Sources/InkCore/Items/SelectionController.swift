import Foundation
import simd

/// Everything the lasso does to the notebook, in one place the tool, the menu and the tests call: select (a loop, a tap), drag (lift,
/// follow, drop), and the actions copy, cut, paste, duplicate and delete. The tool decides WHICH of these a touch is; this decides
/// what each does to the store, the undo stack and the selection state.
///
/// **A drag commits nothing until it is dropped.** `beginDrag` lifts the selection (its strokes leave the page's draw list for the
/// selection layer, same pixels), `updateDrag` only changes the transform the layer draws with (one uniform, whatever the number of
/// strokes), and `endDrag` records the drop; the commit itself, `flush`, runs right after the frame that shows the last position
/// (`schedule`: the next main-queue turn) so a big transform edit never lands inside a frame, and it is ONE command: the strokes
/// replaced by their moved versions, on top of the target page, the target being the page under the selection's middle. Until it ran
/// the layer keeps drawing the selection at its final place, so no frame shows the strokes missing or twice. Every entry point
/// that reads or writes strokes flushes first.
///
/// **z-order.** A moved, resized or rotated selection comes to the front of its page at the drop (the drag showed it on top of the
/// page, so the drop changes nothing the user saw); undo puts every stroke back at its old place. A pasted selection is on top too.
public final class SelectionController: CommandStackObserver {
  public let state: SelectionState
  public let statistics = SelectionStatistics()
  public let registry: PageItemRegistry
  public var clipboard: ClipboardStore
  /// Renders `rect` of `page` into a PNG for other apps: the GPU part runs when it is called, the returned closure (slow, pure) encodes
  /// the bytes and may run on any queue. Set by the app; nil: the clipboard gets the archive only.
  public var imageProvider: ((_ page: PageID, _ rect: Rect) -> (() -> Data?)?)?
  /// Runs `work` soon on the main queue (the app: the next turn; a test: whenever it likes).
  public var schedule: (_ work: @escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
  /// The page-units offset of a duplicate from its original.
  public static let duplicateOffset = Vec2(24, 24)

  private let store: StrokeStore
  private let commands: CommandStack
  private let layout: () -> NotebookLayout
  private var pending: Drop?
  private var performing = false
  private let encodeQueue = DispatchQueue(label: "ink.clip-image", qos: .utility)

  private struct Drop {
    var transform: Similarity2D
    var target: PageID
    /// The source page's origin minus the target's (notebook units): what the strokes are shifted by to be in the target page's units.
    var offset: Vec2
    var name: String
  }

  public init(
    store: StrokeStore, commands: CommandStack, layout: @escaping () -> NotebookLayout, registry: PageItemRegistry = .standard(),
    clipboard: ClipboardStore = MemoryClipboard(), state: SelectionState = SelectionState()
  ) {
    self.store = store
    self.commands = commands
    self.layout = layout
    self.registry = registry
    self.clipboard = clipboard
    self.state = state
    commands.observers.add(self)
  }

  public var selection: Selection? { state.selection }
  public var hasPendingDrop: Bool { pending != nil }

  // MARK: Layout helpers

  public func frame(of page: PageID) -> PageFrame? { layout().frames.first { $0.id == page } }

  /// The page under a notebook point, or the nearest one (a point in a gap or a margin belongs to the page nearest in y).
  public func frame(nearest point: Vec2) -> PageFrame? {
    let l = layout()
    guard !l.frames.isEmpty else { return nil }
    return l.frames[l.nearestPageIndex(toY: point.y)]
  }

  // MARK: Selecting

  /// The tolerance (page units) the drawn loop is thinned with for the selection's outline: well under a pixel at any zoom the pen draws at.
  public static let outlineTolerance = 0.5

  /// Selects what the loop (points of `frame`'s page, in page units) holds, as an AREA: the loop closed by a straight line from its last
  /// point back to its first (`LassoMask` fills exactly that shape); nothing held clears the selection. The selection keeps that closed
  /// shape as its outline. True if something is selected.
  @discardableResult
  public func select(loop points: [Vec2], on frame: PageFrame) -> Bool {
    flush()
    let started = ProcessInfo.processInfo.systemUptime
    let mask = LassoMask(loop: points, clip: Rect(x: -8, y: -8, width: frame.rect.width + 16, height: frame.rect.height + 16))
    let sets = registry.items(inside: mask, on: frame.id, pageSize: frame.rect.size, store: store)
    let made = Selection(page: frame.id, sets: sets, outline: LassoOutline.simplified(points, tolerance: Self.outlineTolerance))
    statistics.recordSelect(ms: (ProcessInfo.processInfo.systemUptime - started) * 1000, candidates: made?.count ?? 0)
    state.select(made)
    return made != nil
  }

  /// Drops the selection (nothing was changed by selecting it).
  public func clear() {
    flush()
    if state.selection != nil || state.pasteOffer != nil { state.select(nil) }
  }

  /// A tap inside the selected area: the options menu comes up, or goes away when it was up.
  public func toggleMenu() {
    flush()
    guard state.selection != nil else { return }
    state.setMenuVisible(!state.menuVisible)
  }

  public func setMenuVisible(_ visible: Bool) {
    flush()
    state.setMenuVisible(visible)
  }

  public func hideMenu() { state.setMenuVisible(false) }

  /// A hold on empty paper (`PasteHold`) offers "paste" at a notebook point, if the clipboard holds ink: a selection that was up goes (the
  /// paste will make its own). The touch that held is still down; `heldOffer` tells the lasso tool that its lift is not a tap that clears.
  @discardableResult
  public func offerPasteHeld(at point: Vec2) -> Bool {
    flush()
    guard clipboard.hasInk else { return false }
    if state.selection != nil { state.select(nil) }
    state.offerPaste(at: point)
    heldOffer = true
    return true
  }

  /// Set from `offerPasteHeld` until the next touch begins on the lasso: the lift of the finger that held must not clear the offer.
  public private(set) var heldOffer = false

  public func endHeldOffer() { heldOffer = false }

  // MARK: Dragging

  /// The selection leaves its page's draw list for the selection layer.
  public func beginDrag() {
    guard state.selection != nil, !state.isLifted else { return }
    let started = ProcessInfo.processInfo.systemUptime
    state.lift()
    statistics.recordLift(ms: (ProcessInfo.processInfo.systemUptime - started) * 1000)
  }

  /// The lifted selection is drawn with `t` (page units of its page). Costs the page lookup of the target and one uniform.
  public func updateDrag(_ t: Similarity2D) {
    guard let selection = state.selection, state.isLifted, let source = frame(of: selection.page) else { return }
    // Only a move changes the page: a resize or a turn stays on the selection's page (a selection near the bottom of a page grown about
    // its top corner would otherwise jump to the next page, all of it, as soon as its middle passed the edge).
    let moves = abs(t.a - 1) < 1e-12 && abs(t.b) < 1e-12
    let middle = source.rect.origin + t.apply(selection.area.mid)
    let target = moves ? frame(nearest: middle) ?? source : source
    state.move(to: t, target: target.id, offset: source.rect.origin - target.rect.origin)
    pending = nil
  }

  /// The drag is over: it is committed right after the frame that shows it (`flush`).
  public func endDrag(name: String) {
    guard state.isLifted, let target = state.targetPage ?? state.selection?.page else { return }
    pending = Drop(transform: state.transform, target: target, offset: state.targetOffset, name: name)
    schedule { [weak self] in self?.flush() }
  }

  /// The drag is given up: the selection is shown in place again, nothing was changed.
  public func cancelDrag() {
    pending = nil
    if state.isLifted { state.select(state.selection) }
  }

  /// Commits a drop that is waiting: ONE command, one transform edit per page through the store. Called by every entry point before it
  /// touches strokes, and by the scheduled turn after the frame.
  public func flush() {
    guard let drop = pending else { return }
    pending = nil
    guard let selection = state.selection else { return }
    let started = ProcessInfo.processInfo.systemUptime
    if drop.transform.isIdentity && drop.target == selection.page {
      state.select(selection)
      return
    }
    // In the units of the target page: the transform, then the shift between the two pages' origins.
    let moved = drop.target == selection.page ? drop.transform : drop.transform.then(.translation(drop.offset))
    var made: [Relocation] = []
    for set in selection.sets { if let r = set.relocated(by: moved, onto: drop.target, store: store) { made.append(r) } }
    guard !made.isEmpty else { state.select(selection); return }
    let command: Command
    if made.count == 1, let only = made[0].command as? StrokeEditCommand {
      command = TransformCommand(name: drop.name, steps: only.steps)
    } else {
      command = CompositeCommand(name: drop.name, children: made.map { $0.command })
    }
    perform(command)
    // The outline travels with the strokes: the same transform, so the area still holds what it held.
    state.drop(replacing: Selection(page: drop.target, sets: made.map { $0.result }, outline: selection.outline.map { moved.apply($0) }), carrying: moved)
    statistics.recordDrop(ms: (ProcessInfo.processInfo.systemUptime - started) * 1000)
  }

  // MARK: Actions

  /// Puts the selection on the clipboard: the engine's archive at once, a PNG for other apps when it has been made.
  @discardableResult
  public func copy() -> Bool {
    flush()
    guard let selection = state.selection else { return false }
    let archive = ClipboardArchive.encode(selection.sets.map { $0.clipItem() })
    let change = clipboard.write(archive: archive, image: nil)
    if let encode = imageProvider?(selection.page, selection.area) {
      let clipboard = clipboard
      encodeQueue.async {
        guard let png = encode() else { return }
        DispatchQueue.main.async { clipboard.attachImage(png, ifUnchangedSince: change) }
      }
    }
    return true
  }

  /// Copy, then delete: one undo step (the delete's).
  @discardableResult
  public func cut() -> Bool { copy() && delete(name: "cut") }

  @discardableResult
  public func delete(name: String = "delete") -> Bool {
    flush()
    guard let selection = state.selection else { return false }
    let removals = selection.sets.compactMap { $0.removal(store: store) }
    guard !removals.isEmpty else { return false }
    perform(removals.count == 1 ? Self.renamed(removals[0], name) : CompositeCommand(name: name, children: removals))
    state.select(nil)
    return true
  }

  /// A copy of the selection a little way off on the same page, selected.
  @discardableResult
  public func duplicate() -> Bool {
    flush()
    guard let selection = state.selection, let frame = frame(of: selection.page) else { return false }
    let items = selection.sets.map { $0.clipItem() }
    guard let box = ClipboardArchive.bounds(of: items) else { return false }
    let offset = Self.placement(box, centre: box.mid + Self.duplicateOffset, page: frame.rect.size)
    return insert(items, onto: frame.id, offset: offset, name: "duplicate")
  }

  /// Pastes the clipboard centred on the notebook point `point` (on the page under it, or the nearest), as the new selection. False if
  /// the clipboard holds nothing this app can paste.
  @discardableResult
  public func paste(at point: Vec2) -> Bool {
    flush()
    guard let data = clipboard.readArchive(), let items = try? ClipboardArchive.decode(data, registry: registry),
          let box = ClipboardArchive.bounds(of: items), let frame = frame(nearest: point) else { return false }
    let offset = Self.placement(box, centre: point - frame.rect.origin, page: frame.rect.size)
    return insert(items, onto: frame.id, offset: offset, name: "paste")
  }

  private func insert(_ items: [ClipItem], onto page: PageID, offset: Vec2, name: String) -> Bool {
    let made = items.compactMap { $0.pasted(onto: page, offset: offset, store: store) }
    guard !made.isEmpty else { return false }
    perform(made.count == 1 ? Self.renamed(made[0].command, name) : CompositeCommand(name: name, children: made.map { $0.command }))
    state.select(Selection(page: page, sets: made.map { $0.result }))
    return true
  }

  private func perform(_ command: Command) {
    performing = true
    commands.perform(command)
    performing = false
  }

  /// Another stack change (undo, redo, a stroke) ends the selection: what it held may be gone or somewhere else.
  public func commandStackDidChange(_ stack: CommandStack) {
    guard !performing, state.selection != nil || state.pasteOffer != nil else { return }
    pending = nil
    state.select(nil)
  }

  // MARK: Placement

  /// The offset that puts `box` (page units) with its middle at `centre`, moved the least that keeps it inside the page when it fits
  /// (one that is larger than the page is centred on it).
  public static func placement(_ box: Rect, centre: Vec2, page: Vec2) -> Vec2 {
    var offset = centre - box.mid
    for axis in 0..<2 {
      let lo = (axis == 0 ? box.minX : box.minY) + offset[axis], hi = (axis == 0 ? box.maxX : box.maxY) + offset[axis]
      if hi - lo > page[axis] { offset[axis] += page[axis] / 2 - (lo + hi) / 2 } else if lo < 0 { offset[axis] -= lo } else if hi > page[axis] { offset[axis] -= hi - page[axis] }
    }
    return offset
  }

  private static func renamed(_ command: Command, _ name: String) -> Command {
    guard let c = command as? StrokeEditCommand else { return command }
    if c is DeleteCommand { return DeleteCommand(name: name, steps: c.steps) }
    if c is PasteCommand { return PasteCommand(name: name, steps: c.steps) }
    return TransformCommand(name: name, steps: c.steps)
  }
}
