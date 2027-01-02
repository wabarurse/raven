import SwiftUI
import InkCore
import InkImport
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
  /// Pictures of the pages for the server's readers (the MCP server): made after each push, in the background. `ensureOnServer` is the hook for the ask.
  let pictures: PictureSyncService
  /// When the owner last wrote in the open notebook (the pictures wait for it to be still).
  private let writing = WritingActivity()
  let presets: ToolPresets
  let scans: ScansModel
  let export: PageExportModel
  /// The import of ravenh's notebooks (settings).
  let hnoteImport: ImportModel
  /// The library's "Import Goodnotes file" (a model of its own: `GoodnotesImportModel`).
  let goodnotes: GoodnotesImportModel
  private let defaults: UserDefaults
  private static let hudKey = "ravenink.hud"
  /// A test run without a library: one scratch notebook, nothing kept (the engine's UI tests).
  let scratch: Bool
  private let busy = BusyNotebooks()
  private static let scratchID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

  @Published private(set) var records: [NotebookRecord] = []
  @Published private(set) var folders: [FolderRecord] = []
  /// The folder the library shows (nil: the top). Not remembered between launches.
  @Published private(set) var currentFolder: UUID?
  /// What the last folder action could not do (a name that is taken, a folder that cannot go there), for an alert.
  @Published var folderProblem: String?
  @Published private(set) var tabItems: [TabItem] = []
  @Published private(set) var active: NotebookScreenModel?
  @Published private(set) var syncStatus: SyncStatus
  @Published private(set) var notices: [SyncNotice] = []
  @Published var showSettings = false
  /// The library's order (remembered between launches; a test run keeps it in its own suite).
  @Published var sort: LibrarySort {
    didSet { defaults.set(sort.rawValue, forKey: Self.sortKey) }
  }
  private static let sortKey = "ravenink.sort"
  @Published var showPages = false
  /// The scan inbox sheet (scans waiting for a notebook).
  @Published var showScanInbox = false
  /// The performance HUD in the notebook (the header's gauge button; remembered between launches, off at first).
  @Published private(set) var hud: Bool

  init(environment env: AppEnvironment) {
    options = env.options
    library = env.library
    tabs = env.tabs
    settings = env.settings
    previews = env.previews
    presets = env.presets
    scans = env.scans
    export = env.export
    let importSettings = env.settings
    hnoteImport = env.options.fakeHnotes
      ? ImportModel(library: env.library, makeSource: { GeneratedHnotes.source() })
      : ImportModel(library: env.library, makeSource: { ServerHnoteSource(settings: importSettings) }, makeLookup: { InkApiNotebookLookup(api: InkApi(settings: importSettings)) })
    goodnotes = GoodnotesImportModel(library: env.library, canImport: !env.scratch, pause: env.options.importDelay) { [tabs = env.tabs] in tabs.open($0) }
    defaults = env.defaults
    sort = LibrarySort(rawValue: env.defaults.string(forKey: Self.sortKey) ?? "") ?? .modified
    hud = env.options.hud || env.defaults.bool(forKey: Self.hudKey)
    scratch = env.scratch
    let busy = self.busy
    sync = SyncCoordinator(
      library: env.library, settings: env.settings,
      engine: { SyncEngine(library: env.library, api: InkApi(settings: env.settings), isBusy: { busy.contains($0) }, cover: { env.previews.currentCoverPNG(of: $0) }) })
    pictures = PictureSyncService(
      library: env.library, server: InkApi(settings: env.settings), renderer: PreviewPageRenderer(previews: env.previews), conditions: DeviceConditions(activity: writing),
      state: DefaultsPictureState(defaults: env.defaults), syncRunner: sync)
    sync.runObservers.add(pictures)
    syncStatus = sync.status
    library.observers.add(self)
    tabs.observers.add(self)
    sync.observers.add(self)
    if scratch { tabs.open(Self.scratchID) }
    if let title = options.openTitle, let record = env.library.records.first(where: { $0.title == title }) { tabs.open(record.id) }
    if env.options.seedFolders && !env.scratch { FolderSeed.run(on: env.library) }
    refresh()
    reconcile()
    // A test run drives the sync itself (or has none); the app syncs at launch and when it comes to the front.
    if !options.uiTest { sync.requestSync(after: 1.5) }
    if options.uiTest { sync.setAutomatic(false) }
    // (A launch flag stands in for the picker in a UI test: several paths are separated by "|".)
    if let paths = options.importGoodnotes { goodnotes.importFiles(paths.split(separator: "|").map { URL(fileURLWithPath: String($0)) }) }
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
    folders = library.folders
    if let current = currentFolder, library.folderOf(current) == nil { currentFolder = nil }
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
    if !scratch, library.record(wanted)?.landsOnContent == true {
      model.controller.startsOnContent = true
      library.update(wanted) { $0.landsOnContent = nil }
    }
    model.context.commands.observers.add(writing)
    model.controller.session.movement.cameraObservers.add(writing)
    writing.touch()
    model.controller.openStartedAt = started
    model.controller.previousCloseMs = closeMs
    busy.set([wanted])
    active = model
  }

  // MARK: Library actions

  func open(_ id: UUID) { tabs.open(id) }

  /// Another notebook of the library as the page overview's "Move" sees it (its package is written straight, nothing is opened).
  func destination(for notebook: UUID) -> PageTransferDestination { NotebookPageDestination(library: library, target: .existing(notebook)) }

  /// A notebook the moved pages make (made when they arrive, gone again when the move is undone).
  func newNotebookDestination(template: PageTemplate) -> PageTransferDestination { NotebookPageDestination(library: library, target: .newNotebook(title: "Moved pages", template: template)) }

  func showLibrary() { tabs.showLibrary() }
  func closeTab(_ id: UUID) { tabs.close(id) }

  @discardableResult
  func newNotebook() -> UUID? {
    guard !scratch, let record = try? library.create(title: "Untitled", template: TemplatePreferences().template, in: currentFolder) else { return nil }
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

  // MARK: Folders

  func openFolder(_ id: UUID?) { currentFolder = id.flatMap { library.folderOf($0)?.id } }

  /// One level up (the top stays the top).
  func goUp() { currentFolder = currentFolder.flatMap { library.folderOf($0) }.flatMap { library.parentID(of: $0) } }

  @discardableResult
  func createFolder(named name: String) -> Bool { attempt { _ = try library.createFolder(name: name, in: currentFolder) } }

  @discardableResult
  func renameFolder(_ id: UUID, to name: String) -> Bool { attempt { try library.renameFolder(id, to: name) } }

  @discardableResult
  func moveFolder(_ id: UUID, to parent: UUID?) -> Bool { attempt { try library.moveFolder(id, to: parent) } }

  @discardableResult
  func moveNotebook(_ id: UUID, to folder: UUID?) -> Bool { attempt { try library.moveNotebook(id, to: folder) } }

  func deleteFolder(_ id: UUID, contents: Bool) {
    if contents {
      // Notebooks that go with the folder: close their tabs first.
      let inside = library.subtree(of: id)
      for record in library.records where library.folderID(of: record).map({ inside.contains($0) }) == true {
        tabs.close(record.id)
        previews.forget(notebook: record.id)
      }
    }
    library.deleteFolder(id, contents: contents)
  }

  /// A folder with nothing in it (deleting it needs no question).
  func isEmpty(folder id: UUID) -> Bool {
    library.notebookCounts()[id] == nil && !library.folders.contains { library.parentID(of: $0) == id }
  }

  private func attempt(_ change: () throws -> Void) -> Bool {
    do { try change(); return true } catch {
      folderProblem = (error as? NotebookLibrary.Failure)?.description ?? "\(error)"
      return false
    }
  }

  func title(of id: UUID) -> String { scratch ? "Notebook" : (library.record(id)?.title ?? "Untitled") }
  func isBookmarked(_ id: UUID) -> Bool { library.record(id)?.bookmarked ?? false }

  // MARK: Scans

  enum ScanTarget {
    case notebook(UUID)
    case new
  }

  /// The header's "new page > Scan": the scanner, then the pages it returns become pages after the one in view (and leave the scan inbox).
  @MainActor func scanIntoFrontNotebook() {
    guard let model = active else { return }
    Task { @MainActor in
      let result = await scans.scan()
      guard !result.pages.isEmpty else { return }
      guard active?.id == model.id else { showScanInbox = true; return }   // the notebook changed under the camera: the scans wait in the inbox
      let scans = scans
      model.controller.importScannedPages(result.pages) { added in if added { scans.appended(result.items) } }
    }
  }

  /// The library's scan button: the scanner, then a sheet asks which notebook the pages go to (or a new one). They stay in the inbox until they are added.
  @MainActor func scanFromLibrary() {
    Task { @MainActor in
      let result = await scans.scan()
      if !result.items.isEmpty { showScanInbox = true }
    }
  }

  /// "Add to notebook": scans become pages of a notebook (opened if it is not, and brought to the front) or of a new one, then leave the inbox.
  @MainActor func addScans(_ chosen: [ScanItem], to target: ScanTarget) {
    let pages = scans.pages(for: chosen)
    guard !pages.isEmpty else { scans.notice = "These scans could not be read."; return }
    switch target {
    case .notebook(let id): open(id)
    case .new: guard newNotebook() != nil else { return }
    }
    let scans = scans
    // The scans leave the inbox once the pages are in the notebook's file (a failed import or a crash before the save keeps them there).
    active?.controller.importScannedPages(pages) { added in if added { scans.appended(chosen) } }
  }

  func toggleHUD() {
    hud.toggle()
    defaults.set(hud, forKey: Self.hudKey)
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
