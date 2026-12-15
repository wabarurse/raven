import Foundation
import InkCore
#if canImport(Security)
import Security
#endif

/// Where the API token is kept. The Keychain on a device; memory in tests.
public protocol TokenStore: AnyObject {
  func token() -> String
  func setToken(_ token: String)
}

public final class MemoryTokenStore: TokenStore {
  private var value: String
  public init(_ value: String = "") { self.value = value }
  public func token() -> String { value }
  public func setToken(_ token: String) { value = token }
}

#if canImport(Security)
/// The token in the Keychain (a generic password of this app, readable after the first unlock), never in UserDefaults or a file.
public final class KeychainTokenStore: TokenStore {
  private let service: String
  private let account = "api-token"

  public init(service: String = "com.twozero.ravenink") { self.service = service }

  private var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  public func token() -> String {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
    return String(data: data, encoding: .utf8) ?? ""
  }

  public func setToken(_ token: String) {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    SecItemDelete(query as CFDictionary)
    guard !trimmed.isEmpty else { return }
    var q = query
    q[kSecValueData as String] = Data(trimmed.utf8)
    q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    SecItemAdd(q as CFDictionary, nil)
  }
}
#endif

public protocol SyncSettingsObserver: AnyObject {
  func syncSettingsDidChange(_ settings: SyncSettings)
}

/// The server's address and the API token. The address is a preference (UserDefaults), the token a secret (the `TokenStore`).
///
/// A test run pins the address: `RAVEN_TEST_API_URL` (a loopback server) is used instead of whatever is stored, and without it a test run
/// has no server at all (`isPinnedToTest`, nothing is stored or sent), so a test can never reach production.
public final class SyncSettings {
  public static let productionURL = "https://twozero-api.wq0x2e82a.com"
  public let observers = ObserverList<SyncSettingsObserver>()
  private let defaults: UserDefaults
  private let tokens: TokenStore
  private let key = "ravenink.serverURL"
  /// The server a test run talks to (nil outside a test run, and for a test run with no server: then sync is off).
  public let testURL: String?
  public let isTestRun: Bool

  public init(defaults: UserDefaults = .standard, tokens: TokenStore, isTestRun: Bool = false, testURL: String? = nil) {
    self.defaults = defaults
    self.tokens = tokens
    self.isTestRun = isTestRun
    self.testURL = testURL?.isEmpty == false ? testURL : nil
  }

  /// The address typed in settings (the production server when none).
  public var serverURL: String {
    get { defaults.string(forKey: key) ?? Self.productionURL }
    set {
      defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: key)
      observers.notify { $0.syncSettingsDidChange(self) }
    }
  }

  public var token: String {
    get { tokens.token() }
    set {
      tokens.setToken(newValue)
      observers.notify { $0.syncSettingsDidChange(self) }
    }
  }

  /// The base URL the sync uses, or nil when there is none to use: a test run without a test server, or an address that is no URL.
  public var effectiveBaseURL: URL? {
    if isTestRun {
      // Only a loopback server: a test run never reaches production or any other real server, whatever it is handed.
      guard let url = testURL.flatMap({ URL(string: $0) }), let host = url.host?.lowercased(), ["127.0.0.1", "localhost", "::1"].contains(host) else { return nil }
      return url
    }
    var text = serverURL
    while text.hasSuffix("/") { text.removeLast() }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else { return nil }
    return url
  }

  public var isSyncAvailable: Bool { effectiveBaseURL != nil }
}
