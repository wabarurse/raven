import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The app's one shared state object: store + sync + settings. Views read
/// `notes` / `trashed` / `files` / `sync`; every write goes through the repo
/// here, then `changed()` re-reads what views show and schedules a push
/// (local-first: the UI never calls the API for notes).
@MainActor
final class AppModel: ObservableObject {
  let root: URL
  let db: SQLiteDatabase
  let blobs: BlobStore
  let repo: NotesRepo
  let engine: SyncEngine
  let clock: EngineClock

  @Published private(set) var notes: [Note] = []
  /// The trash: most recently trashed first.
  @Published private(set) var trashed: [Note] = []
  @Published private(set) var files: [FileAsset] = []
  @Published private(set) var sync = SyncSnapshot()
  /// The local store has been read at least once (an empty list before that is not "no notes").
  @Published private(set) var loaded = false
  /// The last write that failed, for the screen to show.
  @Published var error: String?

  /// The server address in use, no trailing slash (the engine reads it per request).
  private let server: Shared<String>
  @Published private(set) var serverUrlSetting: String
  /// The api token (server env RAVEN_API_TOKEN), Keychain-backed; "" = none.
  /// Transfers read the Keychain per request, so a save applies to the next sync.
  @Published private(set) var apiTokenSetting: String

  /// Builds the stack. `api` / `blobs` are injectable so tests run against fakes;
  /// the defaults talk to the configured server over `session`.
  init(root: URL = AppConfig.documents, session: URLSession = .shared, api: ApiTransport? = nil, blobs: BlobStore? = nil) throws {
    self.root = root
    if AppConfig.resetAtLaunch {
      for item in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
        try? FileManager.default.removeItem(at: item)
      }
      for key in [AppConfig.serverUrlKey, AppConfig.sortKey, NoteScreenModel.modesKey, NoteScreenModel.positionsKey, NotesListModel.attachmentsCollapsedKey] { UserDefaults.standard.removeObject(forKey: key) }
      ApiTokenStore.write(nil)
    }
    let setting = AppConfig.normalizedServerUrl(UserDefaults.standard.string(forKey: AppConfig.serverUrlKey) ?? "") ?? AppConfig.defaultServerUrl
    let server = Shared(AppConfig.testServerUrl.flatMap(AppConfig.normalizedServerUrl) ?? setting)
    self.server = server
    serverUrlSetting = setting
    apiTokenSetting = ApiTokenStore.read() ?? ""

    db = try SQLiteDatabase(url: AppConfig.databaseUrl(in: root))
    try NotesSchema.migrate(db)
    clock = EngineClock()
    let store = blobs ?? FileBlobStore(root: root, session: session, baseUrl: { server.value })
    self.blobs = store
    repo = NotesRepo(db: db, blobs: store, clock: clock)
    let status = SyncStatusStore()
    engine = SyncEngine(db: db, blobs: store, api: api ?? ApiClient(session: session, baseUrl: { server.value }), clock: clock, status: status, baseUrl: { server.value })

    status.onChange { [weak self] snapshot in
      Task { @MainActor in self?.sync = snapshot }
    }
    let engine = engine
    Task { [weak self] in
      await engine.setOnRemoteChange { Task { @MainActor in self?.reload() } }
    }
    reload()
  }

  // MARK: - Server

  var serverUrlIsOverridden: Bool { AppConfig.testServerUrl != nil }
  /// The address requests go to right now.
  var serverUrl: String { server.value }

  /// Point the app at another server. The pull cursor belongs to the old one,
  /// so it is dropped: the next sync re-reads everything from the new server.
  @discardableResult
  func setServerUrl(_ raw: String) -> Bool {
    guard let url = AppConfig.normalizedServerUrl(raw) else { return false }
    guard url != serverUrlSetting else { return true }
    UserDefaults.standard.set(url, forKey: AppConfig.serverUrlKey)
    serverUrlSetting = url
    if !serverUrlIsOverridden { server.value = url }
    _ = try? db.run("DELETE FROM sync_state WHERE key = ?", [SyncEngine.cursorKey])
    syncSoon()
    return true
  }

  func setApiToken(_ token: String?) {
    ApiTokenStore.write(token)
    apiTokenSetting = ApiTokenStore.read() ?? ""
    syncSoon()
  }

  // MARK: - Data

  /// Re-read what views show. Assigns only what changed, so a sync that
  /// brought nothing new re-renders nothing.
  func reload() {
    let notes = (try? repo.listNotes()) ?? []
    let trashed = (try? repo.listTrashedNotes()) ?? []
    let files = (try? repo.listFiles()) ?? []
    if notes != self.notes {
      self.notes = notes
      cachedIndex = nil
    }
    if trashed != self.trashed { self.trashed = trashed }
    if files != self.files { self.files = files }
    if !loaded { loaded = true }
  }

  /// Call after any local write: refresh what views show, push soon.
  func changed() {
    reload()
    guard !AppConfig.isUnitTestHost else { return }
    Task { await engine.kickPush() }
  }

  /// Run a repo write; a failure lands in `error` instead of being dropped.
  @discardableResult
  private func write<T>(_ failure: String, _ body: () throws -> T) -> T? {
    do {
      let result = try body()
      changed()
      return result
    } catch {
      self.error = failure
      return nil
    }
  }

  func note(_ id: String) -> Note? { notes.first { $0.id == id } }

  private var cachedIndex: NoteIndex?
  /// Links, headings, tags and aliases of every note (search and link
  /// resolution read it). Built on first use after the notes change.
  var noteIndex: NoteIndex {
    if let cachedIndex { return cachedIndex }
    let built = Knowledge.buildIndex(notes.map { NoteDocument(id: $0.id, title: $0.title, content: $0.content) })
    cachedIndex = built
    return built
  }

  func createNote() -> Note? { write("could not create note.") { try repo.createNote() } }

  func setBookmarked(_ id: String, _ bookmarked: Bool) {
    write("could not update the bookmark.") { try repo.updateNote(id, NoteWrite(isBookmarked: bookmarked)) }
  }

  func setPublic(_ id: String, _ isPublic: Bool) {
    write("could not change who can see the note.") { try repo.updateNote(id, NoteWrite(isPublic: isPublic)) }
  }

  /// The editor's autosave. False when the write failed (the draft keeps the text and retries).
  func saveContent(_ id: String, _ content: String) -> Bool {
    do {
      try repo.updateNote(id, NoteWrite(content: content))
      changed()
      return true
    } catch {
      return false
    }
  }

  /// Rename a note; links to it in other notes follow (repo.ts `updateNote`).
  @discardableResult
  func rename(_ id: String, _ title: String) -> Bool {
    write("could not rename this note. please retry.") { try repo.updateNote(id, NoteWrite(title: title)) } != nil
  }

  /// The note a wiki link points at: by title or frontmatter alias, or `note:<id>`.
  /// `offset` is where its heading or block starts, when the link names one.
  func resolveLink(_ target: String, from sourceId: String) -> (note: Note?, offset: Int?, ambiguous: Bool) {
    let found = Knowledge.resolveTarget(noteIndex, sourceId: sourceId, target: target)
    return (found.note.flatMap { note($0.id) }, found.destination, found.ambiguous)
  }

  /// Create the note a link to a missing title asked for.
  func createNote(title: String) -> Note? { write("could not create note.") { try repo.createNote(title: title) } }

  /// The note's read-only web page (shareLinks.ts `shareNoteUrl`): served only while the note is public.
  func shareUrl(_ id: String) -> URL? { URL(string: serverUrl + "/share/note/" + id) }

  // MARK: Attachments

  func file(_ id: String) -> FileAsset? { files.first { $0.id == id } }

  /// The URL a note stores for a file (repo.ts `rowToFile`).
  func fileUrl(_ id: String) -> String { Attachments.stableUrl(base: serverUrl, id: id) }

  /// Import bytes as a new file: cached on this phone at once, uploaded by the next push.
  func importFile(name: String, mimeType: String, bytes: Data) -> FileAsset? {
    do {
      let file = try repo.createFile(name: name, mimeType: mimeType, bytes: bytes)
      changed()
      return file
    } catch {
      return nil
    }
  }

  /// Rename a file; returns what is wrong with the name, or nil when it was saved.
  func renameFile(_ id: String, _ name: String) -> String? {
    do {
      _ = try repo.renameFile(id, name)
      changed()
      return nil
    } catch {
      return (error as? RepoError)?.message ?? "could not rename the attachment."
    }
  }

  /// The file's bytes on this phone: the cached copy, fetched first (with the
  /// api token, through the blob store) when a pull has not brought it yet.
  func localFile(_ file: FileAsset) async -> URL? {
    let rel = NotePaths.original(file.id, file.ext)
    if !blobs.has(rel) {
      do { try await blobs.download(from: fileUrl(file.id), to: rel) } catch { return nil }
    }
    return blobs.localUrl(rel)
  }

  /// The file under its own name. The cache keeps a file pulled from the
  /// server as `original.bin` (the engine's layout: the content URL has no
  /// extension), which is fine for pictures and PDFs, read by their content,
  /// but the video player and the share sheet go by the name: they get a
  /// link to the cached bytes called what the file is called.
  func namedFile(_ file: FileAsset) async -> URL? {
    guard let cached = await localFile(file) else { return nil }
    var name = file.name.replacingOccurrences(of: "/", with: " ")
    if (name as NSString).pathExtension.isEmpty,
       let ext = UTType(mimeType: Attachments.inferredMime(file.name, file.mimeType))?.preferredFilenameExtension {
      name += "." + ext
    }
    let disk = FileManager.default
    let directory = disk.temporaryDirectory.appendingPathComponent("open/\(file.id)", isDirectory: true)
    let target = directory.appendingPathComponent(name)
    do {
      try? disk.removeItem(at: directory)
      try disk.createDirectory(at: directory, withIntermediateDirectories: true)
      do { try disk.linkItem(at: cached, to: target) } catch { try disk.copyItem(at: cached, to: target) }
      return target
    } catch {
      return nil
    }
  }

  func moveToTrash(_ id: String) { write("could not move the note to trash.") { try repo.deleteNote(id) } }

  func restore(_ id: String) { write("could not restore the note.") { try repo.restoreNote(id) } }

  func deleteForever(_ id: String) { write("could not delete the note.") { try repo.hardDeleteNote(id) } }

  // MARK: - Sync schedule

  /// "sync now": pull-to-refresh and the footer pill.
  func syncNow() async {
    guard !AppConfig.isUnitTestHost else { return }
    await engine.syncNow()
  }

  private func syncSoon() {
    guard !AppConfig.isUnitTestHost else { return }
    Task { await engine.syncNow() }
  }

  /// Foreground: sync now and every 30 s. Background: stop the timer and
  /// send what is still queued.
  func onScenePhase(_ phase: ScenePhase) {
    guard !AppConfig.isUnitTestHost else { return }
    switch phase {
    case .active: Task { await engine.startAutoSync() }
    case .background: Task { await engine.stopAutoSync(); await engine.syncNow() }
    default: break
    }
  }
}
