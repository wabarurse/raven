import SwiftUI
import InkCore
import InkLibrary
import InkUI

struct TabItem: Identifiable, Equatable {
  let id: UUID
  let title: String
}

/// The notebooks that must not be replaced by the sync (the one open for editing). Read from the sync's thread, written from the main one.
final class BusyNotebooks {
  private let lock = NSLock()
  private var ids: Set<UUID> = []
  func set(_ new: Set<UUID>) { lock.lock(); ids = new; lock.unlock() }
  func contains(_ id: UUID) -> Bool { lock.lock(); defer { lock.unlock() }; return ids.contains(id) }
}

/// The app's one view model: the library, the tabs, the notebook in front, the sync's status. The screens read what it publishes and call its methods;
/// none of them touches the library's files or the network. Observer of the library, the tabs and the sync.
final class AppModel: ObservableObject, NotebookLibraryObserver, OpenTabsObserver, SyncStatusObserver {
  let options: InkLaunchOptions
  let library: NotebookLibrary
  let tabs: OpenTabs
  let settings: SyncSettings
  let sync: SyncCoordinator
  let previews: PreviewService
  let presets: ToolPresets
  let scans: ScansModel
  /// A test run without a library: one scratch notebook, nothing kept (the engine's UI tests).
  let scratch: Bool
  private let busy = BusyNotebooks()
  private static let scratchID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

  @Published private(set) var records: [NotebookRecord] = []
  @Published private(set) var tabItems: [TabItem] = []
  @Published private(set) var active: NotebookScreenModel?
  @Published private(set) var syncStatus: SyncStatus
  @Published private(set) var notices: [SyncNotice] = []
  @Published var showSettings = false
  @Published var showPages = false

  init(environment env: AppEnvironment) {
    options = env.options
    library = env.library
    tabs = env.tabs
    settings = env.settings
    previews = env.previews
    presets = env.presets
    scans = env.scans
    scratch = env.scratch
    let busy = self.busy
    sync = SyncCoordinator(
      library: env.library, settings: env.settings,
      engine: { SyncEngine(library: env.library, api: InkApi(settings: env.settings), isBusy: { busy.contains($0) }) })
    syncStatus = sync.status
    library.observers.add(self)
    tabs.observers.add(self)
    sync.observers.add(self)
    if scratch { tabs.open(Self.scratchID) }
    refresh()
    reconcile()
    // A test run drives the sync itself (or has none); the app syncs at launch and when it comes to the front.
    if !options.uiTest { sync.requestSync(after: 1.5) }
    if options.uiTest { sync.setAutomatic(false) }
  }

  // MARK: Observers

  func libraryDidChange(_ library: NotebookLibrary) { refresh() }
  func openTabsDidChange(_ tabs: OpenTabs) { refresh(); reconcile() }
  func syncStatusDidChange(_ coordinator: SyncCoordinator) {
    syncStatus = coordinator.status
    notices = coordinator.notices
  }

  private func refresh() {
    guard !scratch else {
      tabItems = [TabItem(id: Self.scratchID, title: "Notebook")]
      return
    }
    records = library.records
    let existing = Set(records.map { $0.id })
    if tabs.open.contains(where: { !existing.contains($0) }) { tabs.prune(keeping: existing); return }
    tabItems = tabs.open.compactMap { id in library.record(id).map { TabItem(id: id, title: $0.title) } }
  }

  /// Makes the notebook in front the one the tabs say: saves and drops the one that was, builds the one that is.
  private func reconcile() {
    let wanted = tabs.active
    guard wanted != active?.id else { return }
    let started = CACurrentMediaTime()
    if let old = active {
      old.retire()
      showPages = false
    }
    let closeMs = (CACurrentMediaTime() - started) * 1000
    active = nil
    busy.set([])
    guard let wanted else { return }
    let context: InkNotebookContext
    if scratch {
      context = InkNotebookContext.open(options: options)
    } else {
      guard library.record(wanted) != nil else { tabs.close(wanted); return }
      library.markOpened(wanted)
      context = InkNotebookContext.open(options: options, notebookURL: library.packageURL(wanted))
    }
    let library = library
    let model = NotebookScreenModel(id: wanted, context: context) { [weak library, document = context.document] in
      guard let library, library.record(wanted) != nil else { return }
      library.noteSaved(wanted, summary: NotebookSummary(pages: document.pages))
    }
    model.controller.openStartedAt = started
    model.controller.previousCloseMs = closeMs
    busy.set([wanted])
    active = model
  }

  // MARK: Library actions

  func open(_ id: UUID) { tabs.open(id) }
  func showLibrary() { tabs.showLibrary() }
  func closeTab(_ id: UUID) { tabs.close(id) }

  @discardableResult
  func newNotebook() -> UUID? {
    guard !scratch, let record = try? library.create(title: "Untitled", template: TemplatePreferences().template) else { return nil }
    tabs.open(record.id)
    return record.id
  }

  func rename(_ id: UUID, to title: String) { library.rename(id, to: title) }
  func toggleBookmark(_ id: UUID) { if let r = library.record(id) { library.setBookmarked(id, !r.bookmarked) } }

  func delete(_ id: UUID) {
    tabs.close(id)
    library.delete(id)
    previews.forget(notebook: id)
  }

  func title(of id: UUID) -> String { scratch ? "Notebook" : (library.record(id)?.title ?? "Untitled") }
  func isBookmarked(_ id: UUID) -> Bool { library.record(id)?.bookmarked ?? false }

  // MARK: Scans

  enum ScanTarget {
    case notebook(UUID)
    case new
  }

  /// The tool row's scan button: the scanner, then the pages it returns become pages after the one in view (and are kept in the scanned-pages pool).
  @MainActor func scanIntoFrontNotebook() {
    guard let model = active else { return }
    Task { @MainActor in
      let pages = await scans.scan()
      guard !pages.isEmpty, active?.id == model.id else { return }
      model.controller.importScannedPages(pages)
    }
  }

  /// The library's "scan" button: into the pool only.
  @MainActor func scanIntoPool() { Task { @MainActor in _ = await scans.scan() } }

  /// "Add to notebook": kept scans become pages of a notebook that is open (it comes to the front) or of a new one.
  @MainActor func addScans(_ chosen: [ScanItem], to target: ScanTarget) {
    let pages = scans.pages(for: chosen)
    guard !pages.isEmpty else { scans.notice = "These scans could not be read."; return }
    switch target {
    case .notebook(let id): open(id)
    case .new: guard newNotebook() != nil else { return }
    }
    active?.controller.importScannedPages(pages)
  }

  // MARK: Sync

  func syncNow() { sync.syncNow() }
  func dismissNotice(_ id: UUID) { sync.dismissNotice(id) }

  /// The app left the foreground: the notebook in front is saved now.
  func saveAll() { active?.close() }

  func appBecameActive() { if !options.uiTest { sync.syncNow() } }

  // MARK: PDFs handed over by another app ("open in")

  func openPDF(_ url: URL) {
    guard url.pathExtension.lowercased() == "pdf" else { return }
    if let active { active.controller.importPDF(at: url); return }
    guard !scratch, let id = newNotebook() else { return }
    library.rename(id, to: url.deletingPathExtension().lastPathComponent)
    active?.controller.importPDF(at: url)
  }
}
