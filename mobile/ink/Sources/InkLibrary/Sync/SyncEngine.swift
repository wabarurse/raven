import Foundation
import InkCore

/// Something the sync decided that the owner should know: two devices changed the same notebook, and one version lost. Nothing is ever
/// thrown away: the losing version is kept as a notebook of its own, "(conflict copy)".
public struct SyncNotice: Equatable, Identifiable {
  public enum Kind: Equatable {
    /// This device's version was the later edit: it replaced the server's.
    case keptThisDevice
    /// The server's version was the later edit: it replaced this device's, which is kept as a copy.
    case tookServerKeptCopy
    /// Another device deleted the notebook after this device's last edit; the notebook is gone here and this device's version is kept as a copy.
    case deletedElsewhereKeptCopy
    /// This device deleted a notebook that another device edited later: it is back.
    case restoredFromServer
  }

  public let id = UUID()
  public var kind: Kind
  public var title: String
  public var copyID: UUID?

  public var message: String {
    switch kind {
    case .keptThisDevice:
      return copyID == nil
        ? "“\(title)” was deleted on another device before your later edit, so it stays."
        : "“\(title)” was changed on two devices. This device's edit was the later one; the other device's version is kept as a copy."
    case .tookServerKeptCopy: return "“\(title)” was changed on two devices. The other device's edit was the later one and replaced this one. Your version is kept as a copy."
    case .deletedElsewhereKeptCopy: return "“\(title)” was deleted on another device after your last edit. Your version is kept as a copy."
    case .restoredFromServer: return "“\(title)” was edited on another device after you deleted it, so it is back."
    }
  }
}

public struct SyncReport: Equatable {
  /// Notebooks downloaded (new or changed elsewhere), notebooks sent, notebooks removed here because they were deleted elsewhere.
  public var pulled = 0
  public var pushed = 0
  public var removed = 0
  /// Folders taken from the server and sent to it.
  public var foldersPulled = 0
  public var foldersPushed = 0
  /// Notebooks not touched because they are open for editing; they are taken after the owner leaves them.
  public var deferred = 0
  public var notices: [SyncNotice] = []
  /// The notebooks whose push was applied this run (their page pictures follow: `PictureSyncService`).
  public var pushedNotebooks: [UUID] = []
  /// Conflict copies made this run (their own push follows).
  var copiesMade = 0

  public init() {}
}

/// Pulls what changed on the server and pushes what changed here: the notebook-level last-writer-wins of the protocol (`backend/internal/inknotes`).
///
///   1. pull everything after the cursor; for each notebook, decide (see `receive`); for each deletion, decide (see `receive(deletion:)`);
///   2. push each notebook with local changes: its changed files first (every blob is named by its content hash, so an interrupted or a
///      losing push leaves only harmless extra blobs and never replaces a file the server's row lists), then its metadata; the server
///      answers applied or rejected (another device's later edit won).
///
/// A notebook open for editing (`isBusy`) is never replaced under the owner's pen: it is taken on a later sync, after it is closed.
/// Local-first: nothing here is called from a screen; the coordinator runs it.
public final class SyncEngine {
  private let library: NotebookLibrary
  private let api: InkApi
  private let isBusy: (UUID) -> Bool
  /// The notebook's cover as a PNG when this device has drawn a current one (nil: none yet). The server keeps it for other readers (raven-tui previews it).
  private let cover: (NotebookRecord) -> Data?
  private let now: () -> Date
  private let digests = DigestCache()

  public init(library: NotebookLibrary, api: InkApi, isBusy: @escaping (UUID) -> Bool = { _ in false }, cover: @escaping (NotebookRecord) -> Data? = { _ in nil }, now: @escaping () -> Date = Date.init) {
    self.library = library
    self.api = api
    self.isBusy = isBusy
    self.cover = cover
    self.now = now
  }

  public func sync() async throws -> SyncReport {
    var report = SyncReport()
    try? FileManager.default.removeItem(at: staging)
    let pull = try await api.pull(since: library.syncCursor)
    // Folders first: a notebook arrives into a tree that is already here.
    for remote in pull.folders { receive(folder: remote, &report) }
    for tombstone in pull.deletedFolders { receive(deletedFolder: tombstone) }
    for remote in pull.notebooks {
      do { try await receive(remote, &report) } catch is ChangedMeanwhile { report.deferred += 1 }
    }
    for tombstone in pull.deleted { receive(deletion: tombstone, &report) }
    // A notebook that was deferred is pulled again next time: the cursor stays behind it.
    if report.deferred == 0 { library.syncCursor = max(library.syncCursor, pull.revision) }
    var rounds = 0
    repeat {
      report.copiesMade = 0
      try await pushDirtyFolders(&report)
      try await pushDirty(&report)
      rounds += 1
    } while report.copiesMade > 0 && rounds < 3
    return report
  }

  // MARK: Pulling

  private func receive(_ remote: WireNotebook, _ report: inout SyncReport) async throws {
    guard let id = UUID(uuidString: remote.id) else { return }
    guard let local = library.record(id) else {
      try await download(remote, over: nil)
      report.pulled += 1
      return
    }
    if remote.revision <= local.sync.serverRevision { return }

    if local.isDeleted {
      if remote.editedAt > (local.deletedAt ?? .distantPast) {
        library.update(id) { $0.deletedAt = nil }
        try await download(remote, over: local)
        report.pulled += 1
        report.notices.append(SyncNotice(kind: .restoredFromServer, title: remote.title, copyID: nil))
      } else {
        library.update(id) { $0.sync.serverRevision = remote.revision }
      }
      return
    }
    if !local.sync.dirty {
      if isBusy(id) { report.deferred += 1; return }
      // Only the metadata changed (a rename, a bookmark, a move to another folder): nothing to download.
      if contentMatches(remote, local) {
        var raced = false
        library.update(id) { record in
          guard !record.sync.dirty, record.editedAt == local.editedAt else { raced = true; return }
          record.title = remote.title
          record.bookmarked = remote.bookmarked
          record.createdAt = remote.createdAt
          record.editedAt = remote.editedAt
          record.folderID = remote.folderId.flatMap { UUID(uuidString: $0) }
          record.sync.serverRevision = remote.revision
          record.sync.lastSyncedAt = self.now()
        }
        if raced { report.deferred += 1 } else { report.pulled += 1 }
        return
      }
      try await download(remote, over: local)
      report.pulled += 1
      return
    }
    // Both sides changed since they last agreed: the later edit wins, the other is kept.
    if remote.editedAt > local.editedAt {
      if isBusy(id) { report.deferred += 1; return }
      let copy = try library.makeConflictCopy(of: id)
      report.copiesMade += 1
      try await download(remote, over: local)
      report.pulled += 1
      report.notices.append(SyncNotice(kind: .tookServerKeptCopy, title: local.title, copyID: copy.id))
    } else {
      // Ours is later: agree on the server's revision as the base, so the push that follows is a plain one.
      // The other device's version is about to be replaced on the server: it is kept here as a copy (and goes up as one).
      let copy = try await download(remote, over: nil, asCopy: true)
      report.copiesMade += 1
      library.update(id) { $0.sync.serverRevision = remote.revision }
      report.notices.append(SyncNotice(kind: .keptThisDevice, title: local.title, copyID: copy))
    }
  }

  // MARK: Folders

  /// A folder is as small as a record can be: its whole content is its name and its parent, so the later edit simply wins (no copy to keep).
  private func receive(folder remote: WireFolder, _ report: inout SyncReport) {
    guard let id = UUID(uuidString: remote.id) else { return }
    func take(over local: FolderRecord?) {
      var folder = local ?? FolderRecord(id: id, parentID: nil, name: remote.name, now: now())
      folder.name = remote.name
      folder.parentID = remote.parentId.flatMap { UUID(uuidString: $0) }
      folder.createdAt = remote.createdAt
      folder.editedAt = remote.editedAt
      folder.deletedAt = nil
      folder.deletesContents = false
      folder.sync.serverRevision = remote.revision
      folder.sync.dirty = false
      folder.sync.lastSyncedAt = now()
      library.insertFolder(folder)
      report.foldersPulled += 1
    }
    guard let local = library.folder(id) else { take(over: nil); return }
    if remote.revision <= local.sync.serverRevision { return }
    if local.isDeleted {
      if remote.editedAt > (local.deletedAt ?? .distantPast) { take(over: local) } else { library.updateFolder(id) { $0.sync.serverRevision = remote.revision } }
      return
    }
    if !local.sync.dirty || remote.editedAt > local.editedAt { take(over: local); return }
    // Ours is later: agree on the server's revision as the base, so the push that follows is a plain one.
    library.updateFolder(id) { $0.sync.serverRevision = remote.revision }
  }

  private func receive(deletedFolder tombstone: WireTombstone) {
    guard let id = UUID(uuidString: tombstone.id), let local = library.folder(id) else { return }
    if local.isDeleted || !local.sync.dirty || local.editedAt <= (tombstone.editedAt ?? .distantPast) {
      library.purgeFolder(id)
    } else {
      // Edited here after the deletion: the edit wins, and its push brings the folder back.
      library.updateFolder(id) { $0.sync.serverRevision = tombstone.revision }
    }
  }

  /// Sends the folders with local changes in one request, a parent before its children (deletions last). The server may answer with a row that differs
  /// (a suffixed name, a parent deleted meanwhile) or with the winner of a conflict: this device takes it.
  private func pushDirtyFolders(_ report: inout SyncReport) async throws {
    let dirty = library.allFolders.filter { $0.sync.dirty }
    guard !dirty.isEmpty else { return }
    let live = dirty.filter { !$0.isDeleted }.sorted { depth(of: $0) < depth(of: $1) }
    let dead = dirty.filter { $0.isDeleted }
    var sent: [UUID: FolderRecord] = [:]
    for batch in (live + dead).chunked(into: 200) {
      let wire = batch.map { folder in
        sent[folder.id] = folder
        return WireFolder(
          id: folder.id.uuidString.lowercased(), parentId: folder.parentID.flatMap { library.folderOf($0) }.map { $0.id.uuidString.lowercased() }, name: folder.name,
          createdAt: folder.createdAt, editedAt: folder.editedAt, baseRevision: folder.sync.serverRevision, deleted: folder.isDeleted, deleteContents: folder.deletesContents)
      }
      for result in try await api.push(folders: wire, notebooks: [], now: now()).folderResults {
        guard let id = UUID(uuidString: result.id), let was = sent[id] else { continue }
        if result.isApplied {
          if was.isDeleted { library.purgeFolder(id); report.foldersPushed += 1; continue }
          library.updateFolder(id) { current in
            current.sync.serverRevision = result.revision
            current.sync.lastSyncedAt = self.now()
            if let server = result.server {
              current.name = server.name
              current.parentID = server.parentId.flatMap { UUID(uuidString: $0) }
            }
            // Edited again while this went up: still a local change.
            if current.editedAt == was.editedAt { current.sync.dirty = false }
          }
          report.foldersPushed += 1
        } else if let server = result.server {
          if server.deleted { library.purgeFolder(id) } else { receive(folder: server, &report) }
        }
      }
    }
  }

  /// How many folders are above this one (the parents must be sent first).
  private func depth(of folder: FolderRecord) -> Int {
    var depth = 0
    var at = folder
    while let parent = at.parentID.flatMap({ library.folder($0) }), depth < NotebookLibrary.maxFolderDepth {
      depth += 1
      at = parent
    }
    return depth
  }

  /// The files the server lists are the ones this device last uploaded or downloaded (the cover aside, which is never downloaded).
  private func contentMatches(_ remote: WireNotebook, _ local: NotebookRecord) -> Bool {
    guard !remote.manifestHash.isEmpty, local.sync.serverRevision > 0 else { return false }
    let listed = Dictionary(uniqueKeysWithValues:
      [("manifest", remote.manifestHash)] + remote.pages.map { ("pages/" + $0.id.lowercased(), $0.hash) } + remote.assets.map { ("assets/" + $0.lowercased(), $0.lowercased()) })
    return listed == local.sync.uploaded.filter { $0.key != "cover" }
  }

  private func receive(deletion tombstone: WireTombstone, _ report: inout SyncReport) {
    guard let id = UUID(uuidString: tombstone.id), let local = library.record(id) else { return }
    if local.isDeleted { library.purge(id); return }
    if !local.sync.dirty {
      if isBusy(id) { report.deferred += 1; return }
      library.purge(id)
      report.removed += 1
      return
    }
    if local.editedAt > (tombstone.editedAt ?? .distantPast) {
      // Edited here after the deletion: the edit wins, and its push brings the notebook back.
      library.update(id) { $0.sync.serverRevision = tombstone.revision }
      report.notices.append(SyncNotice(kind: .keptThisDevice, title: local.title, copyID: nil))
    } else {
      if isBusy(id) { report.deferred += 1; return }
      let copy = try? library.makeConflictCopy(of: id)
      if copy != nil { report.copiesMade += 1 }
      library.purge(id)
      report.removed += 1
      report.notices.append(SyncNotice(kind: .deletedElsewhereKeptCopy, title: local.title, copyID: copy?.id))
    }
  }

  private var staging: URL { library.root.appendingPathComponent("staging") }

  /// Downloads a notebook's files into a staging directory (reusing the pages and assets this device already has), checks them against the
  /// hashes the server listed, then swaps the package in and updates the record. Nothing of the notebook on disk changes until every file is here.
  ///
  /// `asCopy`: the files go into a NEW notebook ("<title> (conflict copy)", a local change to push) instead of the notebook itself: another
  /// device's version that this device's later edit replaces on the server is kept, not thrown away. Returns the copy's id.
  /// A notebook changed locally while its download ran; the download is dropped (`sync` counts it deferred).
  struct ChangedMeanwhile: Error {}

  @discardableResult
  private func download(_ remote: WireNotebook, over local: NotebookRecord?, asCopy: Bool = false) async throws -> UUID? {
    guard let remoteID = UUID(uuidString: remote.id) else { return nil }
    let id = asCopy ? UUID() : remoteID
    let fm = FileManager.default
    let directory = staging.appendingPathComponent(UUID().uuidString)
    let pagesDirectory = directory.appendingPathComponent(NotebookPackage.pagesDirectory)
    let assetsDirectory = directory.appendingPathComponent(DirectoryAssetStore.directoryName)
    try fm.createDirectory(at: pagesDirectory, withIntermediateDirectories: true)
    try fm.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }

    let own = library.packageURL(remoteID)
    let ownFiles = Dictionary(uniqueKeysWithValues: PackageFiles.scan(own).map { ($0.name, $0.url) })
    let notebook = remote.id

    func take(_ name: String, to target: URL, expecting hash: String, blob: InkApi.BlobKind) async throws {
      // An asset is named by its hash (nothing to read); a page or the manifest is hashed (cached) and reused when it is the very file.
      if let url = ownFiles[name], name.hasPrefix("assets/") || (try? digests.digest(of: url, needBytes: false).digest) == hash {
        if (try? fm.linkItem(at: url, to: target)) == nil { try fm.copyItem(at: url, to: target) }
        return
      }
      let data = try await api.get(blob, of: notebook)
      if Digest.hex(data) != hash { throw ApiFailure.badResponse("\(name) does not match its hash") }
      try data.write(to: target)
    }

    guard !remote.manifestHash.isEmpty else { throw ApiFailure.badResponse("the notebook has no manifest") }
    try await take("manifest", to: directory.appendingPathComponent(NotebookPackage.manifestName), expecting: remote.manifestHash, blob: .manifest(hash: remote.manifestHash))
    for page in remote.pages {
      try await take("pages/" + page.id.lowercased(), to: pagesDirectory.appendingPathComponent(Self.pageFileName(page.id)), expecting: page.hash, blob: .page(page.id, hash: page.hash))
    }
    for asset in remote.assets {
      // An asset is named by the hash of its bytes: the name is the check.
      try await take("assets/" + asset.lowercased(), to: assetsDirectory.appendingPathComponent(asset.lowercased() + ".img"), expecting: asset.lowercased(), blob: .asset(asset))
    }
    // The package must read before it replaces anything.
    let opened = try NotebookStorage.open(at: directory, makePages: { [] })
    guard !opened.pages.isEmpty else { throw ApiFailure.badResponse("the notebook has no pages") }
    let summary = NotebookSummary(pages: opened.pages)

    // The notebook was written on this device while its download ran (pages moved into it from another notebook, a save): replacing it now would drop
    // that write. It is taken on a later sync, as a conflict if both sides changed.
    if !asCopy, let local, let current = library.record(id), current.editedAt != local.editedAt || current.sync.dirty != local.sync.dirty || isBusy(id) {
      throw ChangedMeanwhile()
    }
    try library.replacePackage(id, withDirectoryAt: directory)
    if asCopy {
      var copy = NotebookRecord(id: id, title: remote.title + " (conflict copy)", now: now())
      copy.bookmarked = remote.bookmarked
      copy.pageCount = summary.pageCount
      copy.coverTone = summary.coverTone
      copy.hasPDF = summary.hasPDF
      copy.folderID = remote.folderId.flatMap { UUID(uuidString: $0) }
      library.insert(copy)
      return id
    }
    var record = local ?? NotebookRecord(id: id, title: remote.title, now: now())
    record.title = remote.title
    record.bookmarked = remote.bookmarked
    record.createdAt = remote.createdAt
    record.editedAt = remote.editedAt
    record.pageCount = summary.pageCount
    record.coverTone = summary.coverTone
    record.hasPDF = summary.hasPDF
    record.coverStale = true
    record.deletedAt = nil
    record.folderID = remote.folderId.flatMap { UUID(uuidString: $0) }
    record.sync.serverRevision = remote.revision
    record.sync.dirty = false
    record.sync.lastSyncedAt = now()
    record.sync.uploaded = Dictionary(uniqueKeysWithValues:
      [("manifest", remote.manifestHash)] + remote.pages.map { ("pages/" + $0.id.lowercased(), $0.hash) } + remote.assets.map { ("assets/" + $0.lowercased(), $0.lowercased()) })
    library.insert(record)
    return id
  }

  /// The name a downloaded page file is stored under: the package's own (upper case UUID, `NotebookPackage.fileName`), which is what the notebook is read by;
  /// the server's lower case id gives the sync's own name for it.
  static func pageFileName(_ id: String) -> String {
    UUID(uuidString: id).map { NotebookPackage.fileName(for: PageID($0)) } ?? id.lowercased() + ".rinkp"
  }

  // MARK: Pushing

  private func pushDirty(_ report: inout SyncReport) async throws {
    for record in library.allRecords where record.sync.dirty {
      if record.isDeleted {
        let wire = WireNotebook(
          id: record.id.uuidString.lowercased(), title: record.title, createdAt: record.createdAt, editedAt: record.editedAt, baseRevision: record.sync.serverRevision, deleted: true)
        guard let result = try await api.push([wire], now: now()).first else { continue }
        if result.isApplied {
          library.purge(record.id)
          report.pushed += 1
        } else if let server = result.server {
          // Another device edited it after this device deleted it: its edit wins, the notebook comes back.
          try await receive(server, &report)
        }
        continue
      }
      guard FileManager.default.fileExists(atPath: library.packageURL(record.id).appendingPathComponent(NotebookPackage.manifestName).path) else { continue }
      let (wire, uploaded) = try await upload(record)
      guard let result = try await api.push([wire], now: now()).first else { continue }
      if result.isApplied {
        let editedAt = record.editedAt
        library.update(record.id) { current in
          current.sync.serverRevision = result.revision
          current.sync.uploaded = uploaded
          current.sync.lastSyncedAt = self.now()
          // Edited again while this went up: still a local change.
          if current.editedAt == editedAt {
            current.sync.dirty = false
            // The folder it was sent to was deleted meanwhile: the server put it in the nearest one above.
            if let stored = result.folderId.flatMap({ UUID(uuidString: $0) }), stored != current.folderID { current.folderID = stored }
          }
        }
        report.pushed += 1
        report.pushedNotebooks.append(record.id)
        if result.conflict {
          // This device's later edit replaced a version it had not seen (the server sends the row it replaced): that one is kept as a copy.
          var copy: UUID?
          if let replaced = result.server, !replaced.deleted, !replaced.manifestHash.isEmpty {
            copy = try await download(replaced, over: nil, asCopy: true)
            report.copiesMade += 1
          }
          report.notices.append(SyncNotice(kind: .keptThisDevice, title: record.title, copyID: copy))
        }
      } else if let server = result.server {
        try await lose(to: server, local: record, &report)
      }
    }
  }

  /// The server holds a later edit of this notebook: it replaces the local one, which is kept as a copy.
  private func lose(to server: WireNotebook, local: NotebookRecord, _ report: inout SyncReport) async throws {
    if isBusy(local.id) { report.deferred += 1; return }
    let copy = try library.makeConflictCopy(of: local.id)
    report.copiesMade += 1
    if server.deleted {
      library.purge(local.id)
      report.removed += 1
      report.notices.append(SyncNotice(kind: .deletedElsewhereKeptCopy, title: local.title, copyID: copy.id))
    } else {
      try await download(server, over: library.record(local.id))
      report.pulled += 1
      report.notices.append(SyncNotice(kind: .tookServerKeptCopy, title: local.title, copyID: copy.id))
    }
  }

  /// Uploads the files of the notebook that differ from what was uploaded last, and returns the metadata to push and the new upload record.
  private func upload(_ record: NotebookRecord) async throws -> (WireNotebook, [String: String]) {
    let notebook = record.id.uuidString.lowercased()
    var uploaded = record.sync.uploaded
    var manifestHash = ""
    var pages: [WirePageRef] = []
    var assets: [String] = []
    var present: Set<String> = []
    for file in PackageFiles.scan(library.packageURL(record.id)) {
      present.insert(file.name)
      switch file.kind {
      case .asset(let hash):
        // Named by content: uploaded once, never read here.
        if uploaded[file.name] != hash {
          try await api.put(.asset(hash), of: notebook, data: try Data(contentsOf: file.url))
          uploaded[file.name] = hash
        }
        assets.append(hash)
      case .manifest, .page:
        let known = uploaded[file.name]
        var (digest, data) = try digests.digest(of: file.url, needBytes: false)
        if digest != known {
          // Changed since the last upload: read the bytes once, hash THESE bytes, send them.
          (digest, data) = try digests.digest(of: file.url, needBytes: true)
          if digest != known, let data {
            switch file.kind {
            case .manifest: try await api.put(.manifest(hash: digest), of: notebook, data: data)
            case .page(let id): try await api.put(.page(id, hash: digest), of: notebook, data: data)
            case .asset: break
            }
            uploaded[file.name] = digest
          }
        }
        switch file.kind {
        case .manifest: manifestHash = digest
        case .page(let id): pages.append(WirePageRef(id: id, hash: digest))
        case .asset: break
        }
      }
    }
    // The cover: uploaded when this device has a current one and it differs from the last upload (named by nothing: the hash is only this device's memory of it).
    var hasCover = false
    if let png = cover(record), !png.isEmpty {
      let hash = Digest.hex(png)
      if uploaded["cover"] != hash {
        try await api.put(.cover, of: notebook, data: png)
        uploaded["cover"] = hash
      }
      hasCover = true
    } else if uploaded["cover"] != nil {
      hasCover = true   // an older cover is still on the server; the row keeps saying so
    }
    present.insert("cover")
    uploaded = uploaded.filter { present.contains($0.key) }
    let wire = WireNotebook(
      id: notebook, title: record.title, bookmarked: record.bookmarked, pageCount: record.pageCount, coverTone: record.coverTone.rawValue, hasCover: hasCover,
      manifestHash: manifestHash, pages: pages, assets: assets, createdAt: record.createdAt, editedAt: record.editedAt, baseRevision: record.sync.serverRevision,
      folderId: library.folderID(of: record)?.uuidString.lowercased())
    return (wire, uploaded)
  }
}

private extension Array {
  func chunked(into size: Int) -> [[Element]] {
    stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
  }
}
