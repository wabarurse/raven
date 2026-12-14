import Foundation

/// Where the app's data lives and which server it mirrors to. Everything is
/// resolvable without a UI so tests can build the same stack in a temp dir.
enum AppConfig {
  /// The working name (owner decision pending; plan 2026-11-21). The display
  /// name is `CFBundleDisplayName` in Info.plist; the chrome says "raven".
  static let appName = "raven"

  /// Production API (the URL ravenink and raven-tui default to as well).
  static let productionServerUrl = "https://twozero-api.wq0x2e82a.com"
  /// The local dev stack (`make dev`, IS_DEV=true).
  static let localServerUrl = "http://localhost:8080"
  static let serverUrlKey = "raven.serverUrl"
  static let sortKey = "twozero.notes.sort"

  /// The server a fresh install talks to. A Debug build (Xcode run, every test
  /// run) never reaches production on its own: it starts on the local dev
  /// stack, and production has to be typed into settings. Release = production.
  static var defaultServerUrl: String {
    #if DEBUG
    localServerUrl
    #else
    productionServerUrl
    #endif
  }

  /// `-RAVEN_TEST_API_URL <url>` launch argument or RAVEN_TEST_API_URL env var
  /// pins the server for a test run (the same override the desktop binary and
  /// ravenink honour); settings shows it read-only.
  static var testServerUrl: String? {
    let env = ProcessInfo.processInfo.environment["RAVEN_TEST_API_URL"]
    let arg = UserDefaults.standard.string(forKey: "RAVEN_TEST_API_URL")
    let value = (env?.isEmpty == false ? env : arg)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return value?.isEmpty == false ? value : nil
  }

  /// `-RAVEN_UI_TEST 1`: UI-test affordances (Debug builds only).
  static var isUITest: Bool {
    #if DEBUG
    UserDefaults.standard.bool(forKey: "RAVEN_UI_TEST")
    #else
    false
    #endif
  }

  /// `-RAVEN_RESET 1`: wipe Documents/, settings and the stored token at launch
  /// so a test starts empty (Debug builds only).
  static var resetAtLaunch: Bool {
    #if DEBUG
    UserDefaults.standard.bool(forKey: "RAVEN_RESET")
    #else
    false
    #endif
  }

  /// True inside the XCTest host process (the unit-test bundle is injected
  /// into the running app). The host app then never syncs: the tests build
  /// their own stacks against fakes, and nothing from a test run may reach a server.
  static var isUnitTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

  static var documents: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  /// Documents/SQLite/twozero.db: the notes mirror (same file name and schema
  /// as the other apps' local store; this app's own container, nothing migrates).
  static func databaseUrl(in root: URL) -> URL { root.appendingPathComponent("SQLite/twozero.db") }

  /// A server address as the engine wants it: scheme + host, no trailing slash; nil when not a URL.
  static func normalizedServerUrl(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
    return text
  }
}

/// A value read from any thread and written from the main actor (the server
/// address the sync engine and blob transfers use at call time).
final class Shared<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) { stored = value }

  var value: Value {
    get { lock.lock(); defer { lock.unlock() }; return stored }
    set { lock.lock(); stored = newValue; lock.unlock() }
  }
}
