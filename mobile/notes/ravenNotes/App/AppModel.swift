import Combine
import Foundation
import SwiftUI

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
      for key in [AppConfig.serverUrlKey, AppConfig.sortKey] { UserDefaults.standard.removeObject(forKey: key) }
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
    if notes != self.notes { self.notes = notes }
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

  func createNote() -> Note? { write("could not create note.") { try repo.createNote() } }

  func setBookmarked(_ id: String, _ bookmarked: Bool) {
    write("could not update the bookmark.") { try repo.updateNote(id, NoteWrite(isBookmarked: bookmarked)) }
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
