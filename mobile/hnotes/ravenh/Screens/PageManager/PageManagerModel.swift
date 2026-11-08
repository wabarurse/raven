import Combine
import Foundation

/// The select-pages action row (GoodNotes' "Select pages" sheet): what each
/// action is called, its glyph, and whether the data model can do it at all.
/// Rotate and mark-as-seen are shown (so the row matches GoodNotes) but stay
/// disabled: neither has a column in `hnote_pages` nor a field in the sync
/// protocol yet, and guessing one would fork the schema from the server.
enum PageAction: String, CaseIterable, Identifiable {
  case copy, rotate, export, markSeen, move, trash

  var id: String { rawValue }

  var title: String {
    switch self {
    case .copy: return "copy"
    case .rotate: return "rotate"
    case .export: return "export"
    case .markSeen: return "mark as seen"
    case .move: return "move"
    case .trash: return "trash"
    }
  }

  /// A Lucide glyph (`LucideIcon`).
  var icon: String {
    switch self {
    case .copy: return "copy"
    case .rotate: return "rotate-cw-square"
    case .export: return "share"
    case .markSeen: return "square-check"
    case .move: return "log-out"
    case .trash: return "trash-2"
    }
  }

  var isDestructive: Bool { self == .trash }

  /// False when the action needs a schema / sync change first.
  var isSupported: Bool { self != .rotate && self != .markSeen }
}

/// The page manager's view model: browse (tap a page to open it, drag to
/// reorder, + to add) or select (GoodNotes' "Select pages": multi-select, then
/// one of the `PageAction`s). Owns only UI state — mode, selection, the
/// in-flight drag order — and turns intents into writes on its
/// `PageManagerSource`; the pages themselves always come from the source.
@MainActor
final class PageManagerModel: ObservableObject {
  enum Mode { case browse, select }

  let source: PageManagerSource
  @Published var mode: Mode
  @Published private(set) var selection: Set<String> = []
  @Published private(set) var exporting = false
  /// The page order while a drag is in flight (nil otherwise).
  @Published private(set) var dragOrder: [String]?
  @Published private(set) var dragging: String?
  private var subscription: AnyCancellable?

  init(source: PageManagerSource, mode: Mode = .browse) {
    self.source = source
    self.mode = mode
    // Observer: re-render whenever the notebook's pages change underneath.
    subscription = source.changes.sink { [weak self] in self?.objectWillChange.send() }
  }

  // MARK: Reading

  /// The pages as shown: the source's order, or the live order mid-drag.
  var pages: [HnotePage] {
    let pages = source.pages
    guard let dragOrder else { return pages }
    let byId = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0) })
    let ordered = dragOrder.compactMap { byId[$0] }
    return ordered.count == pages.count ? ordered : pages
  }

  var currentPageId: String? { source.activePage?.id }

  /// The selected pages that still exist, in page order (a sync or a delete
  /// can remove one while it is selected).
  var selectedIds: [String] { source.pages.map(\.id).filter(selection.contains) }

  var allSelected: Bool { !source.pages.isEmpty && selectedIds.count == source.pages.count }

  func isSelected(_ pageId: String) -> Bool { selection.contains(pageId) }

  func isEnabled(_ action: PageAction) -> Bool {
    guard action.isSupported, !selectedIds.isEmpty else { return false }
    switch action {
    case .export: return !exporting
    case .move: return !source.moveTargets.isEmpty
    default: return true
    }
  }

  var moveTargets: [Hnote] { source.moveTargets }

  var shareItem: ShareItem? {
    get { source.shareItem }
    set { source.shareItem = newValue }
  }

  // MARK: Selection

  func beginSelecting() { mode = .select }

  func endSelecting() {
    mode = .browse
    selection = []
  }

  func toggle(_ pageId: String) {
    if selection.contains(pageId) { selection.remove(pageId) } else { selection.insert(pageId) }
  }

  /// "select all" / "deselect all".
  func toggleSelectAll() {
    selection = allSelected ? [] : Set(source.pages.map(\.id))
  }

  /// A tap on a thumbnail: selects in select mode; otherwise opens the page.
  /// Returns true when the page manager should close (the page was opened).
  @discardableResult
  func tap(_ pageId: String) -> Bool {
    switch mode {
    case .select:
      toggle(pageId)
      return false
    case .browse:
      guard let index = source.pages.firstIndex(where: { $0.id == pageId }) else { return false }
      source.jump(to: index)
      return true
    }
  }

  // MARK: Actions

  func addPage(template: String) async { await source.addPage(template: template) }

  /// Copy = duplicate each selected page right after itself (the repo's
  /// `duplicatePages`); there is no page clipboard to paste elsewhere yet.
  func copySelected() async { await write { [ids = selectedIds, hnoteId = source.hnoteId] in try $0.duplicatePages(hnoteId, pageIds: ids) } }

  func moveSelected(to target: Hnote) async { await write { [ids = selectedIds] in try $0.movePages(ids, to: target.id) } }

  func trashSelected() async { await write { [ids = selectedIds] in try $0.deletePages(ids) } }

  func exportSelected() async {
    let ids = Set(selectedIds)
    guard !ids.isEmpty, !exporting else { return }
    exporting = true
    await source.exportPdf(pageIds: ids)
    exporting = false
  }

  // MARK: Reorder (drag and drop)

  func beginDrag(_ pageId: String) {
    dragging = pageId
    dragOrder = source.pages.map(\.id)
  }

  /// The dragged page hovers over `targetId`: move it there in the live order.
  func dragEntered(_ targetId: String) {
    guard let dragging, dragging != targetId, var order = dragOrder,
          let from = order.firstIndex(of: dragging), let to = order.firstIndex(of: targetId) else { return }
    order.remove(at: from)
    order.insert(dragging, at: to)
    dragOrder = order
  }

  /// The drop: write the dragged page's new position, then forget the drag.
  func endDrag() async {
    defer { dragging = nil; dragOrder = nil }
    guard let dragging, let order = dragOrder, let index = order.firstIndex(of: dragging) else { return }
    let pages = source.pages
    guard let from = pages.firstIndex(where: { $0.id == dragging }), from != index, index < pages.count else { return }
    let position = pages[index].position
    await write(keepSelection: true) { try $0.reorderPage(dragging, to: position) }
  }

  /// Flush pending ink (copies and moves read the saved blobs), then write.
  private func write(keepSelection: Bool = false, _ body: @escaping (HnoteRepo) throws -> Void) async {
    do {
      try await source.flushAll()
    } catch { return } // flushAll already surfaced the save error
    source.edit(body)
    if !keepSelection { selection = [] }
  }
}
