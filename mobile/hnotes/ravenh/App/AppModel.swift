import Combine
import Foundation
import SwiftUI

/// Where the app's data lives and which server it mirrors to. Everything is
/// resolvable without a UI so tests can build the same stack in a temp dir.
enum AppConfig {
  /// Production API (the URL raven-tui and raven native default to as well).
  static let defaultServerUrl = "https://twozero-api.wq0x2e82a.com"
  static let serverUrlKey = "ravenh.serverUrl"

  /// `-RAVEN_TEST_API_URL <url>` launch argument or RAVEN_TEST_API_URL env var
  /// pins the server for a test run, the same override the desktop binary
  /// honours; Settings shows it read-only.
  static var testServerUrl: String? {
    let env = ProcessInfo.processInfo.environment["RAVEN_TEST_API_URL"]
    let arg = UserDefaults.standard.string(forKey: "RAVEN_TEST_API_URL")
    let value = (env?.isEmpty == false ? env : arg)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return value?.isEmpty == false ? value : nil
  }

  /// `-RAVENH_UI_TEST 1`: exposes the "test ink" / "hold stroke" toolbar
  /// buttons and the `gesture-readout` label the simulator smoke test and the
  /// gesture matrix use (PencilKit ignores finger input on the canvas). Debug
  /// builds only (`scripts/test.mjs` builds Debug); never in a Release build.
  static var isUITest: Bool {
    #if DEBUG
    UserDefaults.standard.bool(forKey: "RAVENH_UI_TEST")
    #else
    false
    #endif
  }

  /// `-RAVENH_RESET 1`: wipe Documents/ at launch so a test starts empty (Debug only).
  static var resetAtLaunch: Bool {
    #if DEBUG
    UserDefaults.standard.bool(forKey: "RAVENH_RESET")
    #else
    false
    #endif
  }

  /// True inside the XCTest host process (the unit-test bundle is injected
  /// into the running app). The host app then never talks to a server: the
  /// tests build their own stacks against a mock session, and nothing from a
  /// test run may reach production.
  static var isUnitTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

  static var documents: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  /// Documents/SQLite/hnotes.db — the same on-device layout the Capacitor app
  /// used (its own container, so nothing is shared or migrated).
  static func databaseUrl(in root: URL) -> URL { root.appendingPathComponent("SQLite/hnotes.db") }
}

/// Lowercase, Apple-native: the whole app's chrome is lowercase like the rest of raven.
enum Chrome {
  static let appName = "ravenh"
}

/// The app's one shared state object: store + sync + settings + the notebook
/// list. Views read `hnotes` / `status`; mutations go through `repo` and then
/// `changed()` so the list refreshes and a debounced push is scheduled.
@MainActor
final class AppModel: ObservableObject {
  let root: URL
  let db: SQLiteDatabase
  let blobs: HnoteBlobs
  let repo: HnoteRepo
  let sync: HnoteSyncClient
  /// The scanned-pages pool (device-local, outside hnotes.db) and its scanner.
  let scans: ScansModel

  @Published private(set) var hnotes: [Hnote] = []
  /// The trash: notebooks moved there, most recently trashed first.
  @Published private(set) var trashed: [Hnote] = []
  @Published private(set) var status = SyncStatus.idle
  @Published private(set) var hydrated = false
  @Published var serverUrlSetting: String {
    didSet { UserDefaults.standard.set(serverUrlSetting, forKey: AppConfig.serverUrlKey) }
  }
  /// The api token (server env RAVEN_API_TOKEN), Keychain-backed; "" = none. The
  /// sync client reads the Keychain per request, so a save applies to the next sync.
  @Published var apiTokenSetting: String {
    didSet { ApiTokenStore.write(apiTokenSetting) }
  }
  /// Self-heal report from the open-time migration pass (Settings shows it).
  let schemaRepairs: [String]

  private var pushTimer: Task<Void, Never>?
  private var scansSubscription: AnyCancellable?

  init(root: URL = AppConfig.documents, session: URLSession = .shared, scanner: ScanSource? = nil) throws {
    self.root = root
    if AppConfig.resetAtLaunch {
      for item in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
        try? FileManager.default.removeItem(at: item)
      }
      // The notebooks' remembered viewports (local, UserDefaults) go with them.
      ViewportStore().removeAll()
      // So do the pen in hand and the saved presets (tests start from the defaults).
      let presetKeys = [ColorPresetStore.defaultsKey, "ravenh.highlighterColorPresets.v1", LegacyToolPreset.defaultsKey]
        + WidthPresetStore.Kind.allCases.map(\.defaultsKey) + InkPreferences.Key.all
      for key in ["ravenh.color", "ravenh.strokeWidth", "ravenh.nib"] + presetKeys {
        UserDefaults.standard.removeObject(forKey: key)
      }
      ApiTokenStore.write(nil)
    }
    db = try SQLiteDatabase(url: AppConfig.databaseUrl(in: root))
    schemaRepairs = try HnoteSchema.migrate(db)
    blobs = HnoteBlobs(root: root, session: session)
    repo = HnoteRepo(db: db, blobs: blobs)
    sync = HnoteSyncClient(db: db, blobs: blobs, session: session)
    scans = ScansModel(store: ScanStore(root: root), source: scanner ?? ScanSources.makeDefault())
    serverUrlSetting = UserDefaults.standard.string(forKey: AppConfig.serverUrlKey) ?? AppConfig.defaultServerUrl
    apiTokenSetting = ApiTokenStore.read() ?? ""
    // The library and the notebook's import sheet follow the scan pool.
    scansSubscription = scans.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    reload()
  }

  // MARK: - Server

  var serverUrlIsOverridden: Bool { AppConfig.testServerUrl != nil }

  var serverUrl: URL? {
    let raw = (AppConfig.testServerUrl ?? serverUrlSetting).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: raw), url.scheme != nil, url.host != nil else { return nil }
    return url
  }

  // MARK: - Data

  func reload() {
    hnotes = (try? repo.listHnotes()) ?? []
    trashed = (try? repo.listTrashedHnotes()) ?? []
    refreshStatus()
    hydrated = (try? HnoteSchema.syncState(db, "hydrated")) == "1"
  }

  /// Call after any local write: refresh what views show, push soon.
  func changed() {
    reload()
    schedulePush()
  }

  func refreshStatus() {
    status.pendingChanges = (try? db.get(
      HnoteSchema.pendingChangesSql)?.int("n")) ?? 0
    status.lastPushAt = try? HnoteSchema.syncState(db, "last_push_at")
    outbox = (
      bookmarks: (try? db.get("SELECT COUNT(*) AS n FROM hnote_bookmarks")?.int("n")) ?? 0,
      tombstones: (try? db.get("SELECT COUNT(*) AS n FROM tombstones")?.int("n")) ?? 0
    )
  }

  /// What the next push sends besides ink: explicit bookmark edits (PATCH per
  /// hnote) and deletions (manifest tombstones). The UI tests read it through
  /// the list footer's `outbox-readout` label.
  @Published private(set) var outbox: (bookmarks: Int, tombstones: Int) = (0, 0)

  // MARK: - Sync schedule

  /// Debounced push after local writes (CanvasConstants.pushDebounce).
  func schedulePush() {
    pushTimer?.cancel()
    pushTimer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(CanvasConstants.pushDebounce * 1_000_000_000))
      guard !Task.isCancelled else { return }
      await self?.runSync(active: true)
    }
  }

  /// "sync now" and the foreground/background hooks. Errors land in
  /// `status.lastError`; a successful pass clears it.
  func runSync(active: Bool) async {
    if AppConfig.isUnitTestHost { return }
    guard let url = serverUrl else {
      status.lastError = "server url is not valid"
      return
    }
    status.syncing = true
    defer { status.syncing = false; refreshStatus() }
    do {
      let pulled = try await sync.onAppState(active: active, baseUrl: url)
      status.lastError = nil
      status.tokenRejected = false
      if pulled || active { reload() }
    } catch {
      status.tokenRejected = ApiAuth.isTokenRejected(error)
      status.lastError = status.tokenRejected ? ApiAuth.rejectedMessage : error.localizedDescription
      reload()
    }
  }

  func onScenePhase(_ phase: ScenePhase) {
    switch phase {
    case .active: Task { await runSync(active: true) }
    case .background: Task { await runSync(active: false) }
    default: break
    }
  }
}
