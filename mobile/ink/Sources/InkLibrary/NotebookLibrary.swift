import Foundation
import InkCore

public protocol NotebookLibraryObserver: AnyObject {
  /// A record was added, changed or removed (told on the main thread).
  func libraryDidChange(_ library: NotebookLibrary)
}

/// The notebooks on this device: an index (`index.json`: one record of metadata per notebook) and one package per notebook (the existing
/// `NotebookPackage` directory, `notebooks/<uuid>.inkbook`), which the engine opens and autosaves as it always did. The library never reads
/// a package's pages; it keeps what a screen needs about each notebook (title, bookmark, page count, paper colour) and what the sync needs
/// (the server's revision, whether there are local changes, what was uploaded).
///
/// Safe to use from the main thread and the sync's thread: every access is under one lock, and observers are told on the main queue. The index is
/// rewritten (atomically) after each change; it is small (a record is a few hundred bytes).
public final class NotebookLibrary {
  public let root: URL
  public let observers = ObserverList<NotebookLibraryObserver>()
  let lock = NSRecursiveLock()
  let now: () -> Date
  var index: Index

  struct Index: Codable {
    var version = 1
    /// The single notebook of the earlier builds (`Documents/notebook.inkbook`) was moved into the library (or there was none to move).
    var legacyMigrated = false
    /// The highest server revision pulled.
    var syncCursor: Int64 = 0
    var notebooks: [NotebookRecord] = []
    /// The folders of the library (flat; the tree is built from `parentID`). An index written before folders has none.
    var folders: [FolderRecord] = []

    init() {}

    enum CodingKeys: String, CodingKey { case version, legacyMigrated, syncCursor, notebooks, folders }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
      legacyMigrated = try c.decodeIfPresent(Bool.self, forKey: .legacyMigrated) ?? false
      syncCursor = try c.decodeIfPresent(Int64.self, forKey: .syncCursor) ?? 0
      notebooks = try c.decodeIfPresent([NotebookRecord].self, forKey: .notebooks) ?? []
      folders = try c.decodeIfPresent([FolderRecord].self, forKey: .folders) ?? []
    }
  }

  public enum Failure: Error, Equatable, CustomStringConvertible {
    case unreadableIndex(String)
    case folderNameTaken(String)
    case missingFolder(UUID)
    case folderCycle
    case folderTooDeep
    case emptyFolderName
    case missing(UUID)
    case notAPackage(String)
    case exists(UUID)

    public var description: String {
      switch self {
      case .unreadableIndex(let why): return "the library's index could not be read: \(why)"
      case .folderNameTaken(let name): return "a folder called “\(name)” is already here"
      case .missingFolder(let id): return "no folder \(id)"
      case .folderCycle: return "a folder cannot go into itself or one of its folders"
      case .folderTooDeep: return "folders are nested too deep"
      case .emptyFolderName: return "a folder needs a name"
      case .missing(let id): return "no notebook \(id)"
      case .notAPackage(let path): return "\(path) is not a notebook"
      case .exists(let id): return "notebook \(id) is already in the library"
      }
    }
  }

  public static let indexName = "index.json"
  public static let packagesDirectory = "notebooks"

  /// Opens (or creates) the library in `root`. A damaged index is an error: the library never replaces what it cannot read (the packages
  /// are still on disk and a later build may read the index again).
  public init(root: URL, now: @escaping () -> Date = Date.init) throws {
    self.root = root
    self.now = now
    try FileManager.default.createDirectory(at: root.appendingPathComponent(Self.packagesDirectory), withIntermediateDirectories: true)
    let file = root.appendingPathComponent(Self.indexName)
    if FileManager.default.fileExists(atPath: file.path) {
      do { index = try JSONDecoder().decode(Index.self, from: try Data(contentsOf: file)) } catch { throw Failure.unreadableIndex("\(error)") }
    } else {
      index = Index()
    }
    recoverOrphans()
  }

  public static let recoveredTitle = "Recovered notebook"

  /// A package in `notebooks/` that the index does not list (the app stopped between moving a package in and writing the index, or the index
  /// could not be written) is listed again, so nothing on disk is ever invisible. A package that does not read is left alone.
  private func recoverOrphans() {
    let directory = root.appendingPathComponent(Self.packagesDirectory)
    let listed = Set(index.notebooks.map { $0.id })
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
    var recovered = false
    for name in names where name.hasSuffix(".inkbook") {
      guard let id = UUID(uuidString: String(name.dropLast(".inkbook".count))), !listed.contains(id),
            let opened = try? NotebookStorage.open(at: packageURL(id), makePages: { [] }), !opened.pages.isEmpty else { continue }
      // Its edit clock is the manifest's last write, not now: a recovered copy of a notebook the server knows must not out-date a later edit
      // made elsewhere.
      let written = (try? FileManager.default.attributesOfItem(atPath: packageURL(id).appendingPathComponent(NotebookPackage.manifestName).path))?[.modificationDate] as? Date
      var record = NotebookRecord(id: id, title: Self.recoveredTitle, now: written ?? now())
      apply(NotebookSummary(pages: opened.pages), to: &record)
      index.notebooks.append(record)
      recovered = true
    }
    if recovered { save() }
  }

  // MARK: Reading

  public func packageURL(_ id: UUID) -> URL {
    root.appendingPathComponent(Self.packagesDirectory).appendingPathComponent(id.uuidString.lowercased() + ".inkbook")
  }

  /// Every notebook that is not deleted, the most recently edited first.
  public var records: [NotebookRecord] {
    locked { index.notebooks.filter { !$0.isDeleted }.sorted { $0.editedAt > $1.editedAt } }
  }

  /// Every record, deletions waiting for the server included (the sync's view).
  public var allRecords: [NotebookRecord] { locked { index.notebooks } }

  public func record(_ id: UUID) -> NotebookRecord? { locked { index.notebooks.first { $0.id == id } } }

  public var syncCursor: Int64 {
    get { locked { index.syncCursor } }
    set { locked { index.syncCursor = newValue; save() } }
  }

  public var legacyMigrated: Bool {
    get { locked { index.legacyMigrated } }
    set { locked { index.legacyMigrated = newValue; save() } }
  }

  // MARK: Creating

  /// A new notebook of one page of `template`.
  @discardableResult
  public func create(title: String = "Untitled", template: PageTemplate, in folder: UUID? = nil) throws -> NotebookRecord {
    var record = NotebookRecord(title: Self.clean(title), now: now())
    record.folderID = folder.flatMap { folderOf($0)?.id }
    let document = Document(pageCount: 1, template: template)
    _ = try NotebookStorage.open(at: packageURL(record.id), makePages: { document.pages }, newPageTemplate: template)
    apply(NotebookSummary(pages: document.pages), to: &record)
    insert(record)
    return record
  }

  /// Takes the package at `directory` into the library (moves it): the earlier builds' single notebook, and an imported file. `id` gives the notebook a
  /// known id (an import derives it from the document's, so importing the same document again finds the notebook instead of making a second); a library
  /// that already has that id (a deleted one included, until the sync has told the server) throws `exists`, and nothing is moved.
  @discardableResult
  public func adopt(directory: URL, title: String, id: UUID? = nil) throws -> NotebookRecord {
    guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(NotebookPackage.manifestName).path) else { throw Failure.notAPackage(directory.path) }
    if let id, allRecords.contains(where: { $0.id == id }) { throw Failure.exists(id) }
    var record = NotebookRecord(title: Self.clean(title), now: now())
    if let id { record.id = id }
    let opened = try NotebookStorage.open(at: directory, makePages: { [] })
    apply(NotebookSummary(pages: opened.pages), to: &record)
    try FileManager.default.moveItem(at: directory, to: packageURL(record.id))
    insert(record)
    return record
  }

  /// Takes a package built elsewhere (an import) into the library under the id, dates and bookmark it comes with (moves it). A record with this id must not exist
  /// (the importer checks first): the record is new, so it is a local change the sync will send.
  @discardableResult
  public func adoptImported(directory: URL, id: UUID, title: String, createdAt: Date, editedAt: Date, bookmarked: Bool, landsOnContent: Bool = false) throws -> NotebookRecord {
    guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(NotebookPackage.manifestName).path) else { throw Failure.notAPackage(directory.path) }
    var record = NotebookRecord(id: id, title: Self.clean(title), now: now())
    record.createdAt = createdAt
    record.editedAt = editedAt
    record.bookmarked = bookmarked
    record.landsOnContent = landsOnContent ? true : nil
    let opened = try NotebookStorage.open(at: directory, makePages: { [] })
    apply(NotebookSummary(pages: opened.pages), to: &record)
    let target = packageURL(id)
    if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
    try FileManager.default.moveItem(at: directory, to: target)
    insert(record)
    return record
  }

  /// A copy of a notebook as it is on this device, kept when the server's version wins a conflict: nothing the owner wrote is lost.
  @discardableResult
  public func makeConflictCopy(of id: UUID) throws -> NotebookRecord {
    guard let original = record(id) else { throw Failure.missing(id) }
    var copy = NotebookRecord(title: Self.clean(original.title + " (conflict copy)"), now: now())
    copy.folderID = original.folderID
    copy.pageCount = original.pageCount
    copy.coverTone = original.coverTone
    copy.hasPDF = original.hasPDF
    try FileManager.default.copyItem(at: packageURL(id), to: packageURL(copy.id))
    insert(copy)
    return copy
  }

  // MARK: Changing

  public func rename(_ id: UUID, to title: String) { edit(id) { $0.title = Self.clean(title) } }

  public func setBookmarked(_ id: UUID, _ on: Bool) { edit(id) { $0.bookmarked = on } }

  /// The notebook was saved with these pages: its summary follows, it is a local change, and its cover is out of date.
  public func noteSaved(_ id: UUID, summary: NotebookSummary) {
    edit(id) { record in
      apply(summary, to: &record)
      record.coverStale = true
    }
  }

  /// Opened by the owner (the "recent" section); not an edit.
  public func markOpened(_ id: UUID) {
    update(id) { $0.openedAt = self.now() }
  }

  /// The cover was drawn. A notebook the server already has but never got a cover for is a change to send (the cover goes up with the next push).
  public func coverDrawn(_ id: UUID) {
    update(id) {
      $0.coverStale = false
      if $0.sync.serverRevision > 0, $0.sync.uploaded["cover"] == nil { $0.sync.dirty = true }
    }
  }

  /// Deletes a notebook: its package goes now; a notebook the server knows stays as a record until the server has been told.
  public func delete(_ id: UUID) {
    locked {
      guard let record = record(id) else { return }
      try? FileManager.default.removeItem(at: packageURL(id))
      if record.sync.serverRevision == 0 {
        index.notebooks.removeAll { $0.id == id }
        save()
        notifyChanged()
      } else {
        edit(id) { $0.deletedAt = self.now() }
      }
    }
  }

  /// Forgets a notebook entirely (the server confirmed its deletion, or deleted it).
  public func purge(_ id: UUID) {
    locked {
      try? FileManager.default.removeItem(at: packageURL(id))
      index.notebooks.removeAll { $0.id == id }
      save()
    }
    notifyChanged()
  }

  // MARK: The sync's calls

  /// Changes a record's metadata without making it a local change (what the server says, bookkeeping).
  public func update(_ id: UUID, _ change: (inout NotebookRecord) -> Void) {
    locked {
      guard let at = index.notebooks.firstIndex(where: { $0.id == id }) else { return }
      change(&index.notebooks[at])
      save()
    }
    notifyChanged()
  }

  public func insert(_ record: NotebookRecord) {
    locked {
      index.notebooks.removeAll { $0.id == record.id }
      index.notebooks.append(record)
      save()
    }
    notifyChanged()
  }

  /// Puts a downloaded package in the place of the notebook's own (the staging directory is moved, not copied).
  public func replacePackage(_ id: UUID, withDirectoryAt staging: URL) throws {
    try locked {
      let target = packageURL(id)
      let fm = FileManager.default
      if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: staging) } else { try fm.moveItem(at: staging, to: target) }
    }
  }

  // MARK: Internals

  func edit(_ id: UUID, _ change: (inout NotebookRecord) -> Void) {
    update(id) { record in
      change(&record)
      record.editedAt = self.now()
      record.sync.dirty = true
    }
  }

  private func apply(_ summary: NotebookSummary, to record: inout NotebookRecord) {
    record.pageCount = summary.pageCount
    record.coverTone = summary.coverTone
    record.hasPDF = summary.hasPDF
  }

  static func clean(_ title: String) -> String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "Untitled" : String(trimmed.prefix(200))
  }

  func locked<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock(); defer { lock.unlock() }
    return try body()
  }

  /// Writes the index. A failure is not fatal here (the next change writes it again) and never loses a package.
  func save() {
    guard let data = try? JSONEncoder().encode(index) else { return }
    try? data.write(to: root.appendingPathComponent(Self.indexName), options: .atomic)
  }

  func notifyChanged() {
    if Thread.isMainThread {
      observers.notify { $0.libraryDidChange(self) }
    } else {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.observers.notify { $0.libraryDidChange(self) }
      }
    }
  }

  /// Rewrites `index.json` (a test reopens the library from it).
  func flushForTests() { locked { save() } }
}

// MARK: The sections and the search

public enum LibrarySection: String, CaseIterable, Equatable {
  case all, bookmarked, recent, pdfs
  /// The pool of scanned pages (not notebooks: the section shows `ScanStore`'s items; `records(in:)` has none for it).
  case scans

  /// The tabs the library shows: every notebook, and the bookmarked ones (the other sections are kept for the model's tests; notebooks with PDFs or scans are in "Notebooks").
  public static let tabs: [LibrarySection] = [.all, .bookmarked]

  public var title: String {
    switch self {
    case .all: return "Notebooks"
    case .bookmarked: return "Bookmarked"
    case .recent: return "Recent"
    case .pdfs: return "PDFs"
    case .scans: return "Scanned pages"
    }
  }
}

/// How the library orders its notebooks (ravenh's three: modified, created, file name), bookmarked ones first in every order, as ravenh did.
public enum LibrarySort: String, CaseIterable, Equatable {
  case modified, created, title

  public var label: String {
    switch self {
    case .modified: return "Modified (new to old)"
    case .created: return "Created (new to old)"
    case .title: return "Title (A to Z)"
    }
  }

  /// `records` in this order (a stable sort: equal keys keep the order they came in).
  public func sorted(_ records: [NotebookRecord]) -> [NotebookRecord] {
    records.enumerated().sorted { a, b in
      let x = a.element, y = b.element
      if x.bookmarked != y.bookmarked { return x.bookmarked }
      switch self {
      case .modified: if x.editedAt != y.editedAt { return x.editedAt > y.editedAt }
      case .created: if x.createdAt != y.createdAt { return x.createdAt > y.createdAt }
      case .title:
        let order = x.title.localizedCaseInsensitiveCompare(y.title)
        if order != .orderedSame { return order == .orderedAscending }
      }
      return a.offset < b.offset
    }.map { $0.element }
  }
}

extension NotebookLibrary {
  /// The notebooks of a section whose title contains `search` (case and diacritics ignored), in the order the section shows them.
  public func records(in section: LibrarySection, search: String = "", sort: LibrarySort? = nil) -> [NotebookRecord] {
    var out = records
    switch section {
    case .all: break
    case .bookmarked: out = out.filter { $0.bookmarked }
    case .pdfs: out = out.filter { $0.hasPDF }
    case .scans: out = []
    case .recent: out = Array(out.sorted { max($0.openedAt ?? .distantPast, $0.editedAt) > max($1.openedAt ?? .distantPast, $1.editedAt) }.prefix(12))
    }
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if !query.isEmpty { out = out.filter { $0.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
    // (The recent section is the most recently opened, whatever the sort.)
    if let sort, section != .recent { out = sort.sorted(out) }
    return out
  }
}
