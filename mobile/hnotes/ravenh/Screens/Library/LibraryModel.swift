import Combine
import Foundation

enum NotebookSort: String, CaseIterable, Identifiable {
  case updated, created, title
  var id: String { rawValue }
  /// LibraryHeader's sort menu wording.
  var label: String {
    switch self {
    case .title: return "file name (a to z)"
    case .updated: return "modified time (new to old)"
    case .created: return "created time (new to old)"
    }
  }
}

/// The header's places (LibraryHeader `section`): files / search / bookmarks,
/// plus the trash (reached from the files header's trash icon, like raven's)
/// and the scanned pages (the pool of paper scans, `Scans/`).
enum ListSection: String { case files, search, bookmarks, trash, scans }

/// The library's view model: which section, the search text, the sort, and
/// the notebook-level writes (create, bookmark, delete). Opening a notebook
/// hands it to `NotebookTabs`. Lives as long as the window (owned by
/// `RootScreen`), so the section and search survive a trip into a notebook.
@MainActor
final class LibraryModel: ObservableObject {
  static let sortKey = "ravenh.sort"

  @Published var section = ListSection.files
  @Published var query = ""
  @Published var sort: NotebookSort { didSet { defaults.set(sort.rawValue, forKey: Self.sortKey) } }
  /// The last failed write, for the screen's alert.
  @Published var error: String?

  let app: AppModel
  let tabs: NotebookTabs
  private let defaults: UserDefaults
  private var subscription: AnyCancellable?

  init(app: AppModel, tabs: NotebookTabs, defaults: UserDefaults = .standard) {
    self.app = app
    self.tabs = tabs
    self.defaults = defaults
    sort = NotebookSort(rawValue: defaults.string(forKey: Self.sortKey) ?? "") ?? .updated
    // Observer: the visible rows follow the store.
    subscription = app.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
  }

  var visible: [Hnote] { Self.visible(app.hnotes, section: section, query: query, sort: sort) }

  /// Bookmarked first, then by the chosen sort; the section filters.
  static func visible(_ hnotes: [Hnote], section: ListSection, query: String, sort: NotebookSort) -> [Hnote] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    return hnotes
      .filter { section != .bookmarks || $0.isPinned }
      .filter { section != .search || needle.isEmpty || $0.displayTitle.lowercased().contains(needle) }
      .sorted { a, b in
        if a.isPinned != b.isPinned { return a.isPinned }
        switch sort {
        case .title: return a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle) == .orderedAscending
        case .created: return a.createdAt > b.createdAt
        case .updated: return a.updatedAt > b.updatedAt
        }
      }
  }

  var emptyText: String {
    switch section {
    case .bookmarks: return "bookmark a handwritten note to see it here."
    case .trash: return "nothing in trash."
    case .scans: return ScannedPagesView.emptyText
    case .search: return "no handwritten notes match that search."
    case .files: return app.status.syncing && !app.hydrated ? "loading handwritten notes…" : "no handwritten notes yet. tap + to start one."
    }
  }

  // MARK: Intents

  func open(_ hnote: Hnote) { tabs.open(hnote.id) }

  /// Create a notebook with its first page and open it in a new tab.
  @discardableResult
  func create(layout: HnoteLayout, template: String) -> Bool {
    do {
      let hnote = try app.repo.createHnote(layout: layout)
      try app.repo.createPage(hnote.id, template: template)
      app.changed()
      tabs.open(hnote.id)
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  func toggleBookmark(_ hnote: Hnote) {
    do {
      _ = try app.repo.updateHnote(hnote.id, isPinned: !hnote.isPinned)
      app.changed()
    } catch { self.error = error.localizedDescription }
  }

  /// raven's "move to trash" (no confirmation — the trash is the undo). Its
  /// tab closes; the viewport is kept for a restore.
  func moveToTrash(_ hnote: Hnote) {
    do {
      try app.repo.trashHnote(hnote.id)
      tabs.close(hnote.id)
      app.changed()
    } catch { self.error = error.localizedDescription }
  }
}
