import Foundation
import Security

/// The shared api token (server env `RAVEN_API_TOKEN`), kept in the Keychain —
/// the desktop and Capacitor apps keep theirs under `twozero.apiToken` in
/// per-device storage. Empty = send nothing (a server without a token).
enum ApiTokenStore {
  static let service = "com.twozero.raven.native"
  static let account = "api-token"

  private static var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  /// The stored token, or nil when none (or an empty one) is stored.
  static func read() -> String? {
    var item = query
    item[kSecReturnData as String] = true
    item[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: AnyObject?
    guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
    let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return token.isEmpty ? nil : token
  }

  /// Store (or, with nil / blank, remove) the token.
  @discardableResult
  static func write(_ token: String?) -> Bool {
    let value = (token ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    SecItemDelete(query as CFDictionary)
    guard !value.isEmpty else { return true }
    var item = query
    item[kSecValueData as String] = Data(value.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    let status = SecItemAdd(item as CFDictionary, nil)
    if status != errSecSuccess { NSLog("[raven] keychain write failed: %d", status) }
    return status == errSecSuccess
  }
}

/// How the token travels: `Authorization: Bearer <token>` on requests to our
/// own API only — never to a presigned object-store URL a response points at.
/// Port of `authHeaders` / `authHeadersFor` / `isApiTokenRejected` in
/// the former TypeScript engine's `apiFetch.ts`.
enum ApiAuth {
  static func headers(token: String?) -> [String: String] {
    guard let token, !token.isEmpty else { return [:] }
    return ["Authorization": "Bearer \(token)"]
  }

  static func headers(token: String?, for url: URL, base: URL) -> [String: String] {
    let origin = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let target = url.absoluteString
    guard target == origin || target.hasPrefix(origin + "/") || target.hasPrefix(origin + "?") else { return [:] }
    return headers(token: token)
  }

  /// The server has RAVEN_API_TOKEN set and ours is missing or wrong: a 401
  /// from a JSON call (`ApiError`) or a blob transfer ("… failed (401): …").
  static func isTokenRejected(_ error: Error) -> Bool {
    if let api = error as? ApiError { return api.status == 401 || api.code == "UNAUTHORIZED" }
    return error.localizedDescription.contains("(401)")
  }

  /// The server did not answer: the apps reach it over the tailnet, so say so.
  static func isUnreachable(_ error: Error) -> Bool {
    if let api = error as? ApiError { return api.isNetwork }
    if let url = error as? URLError { return url.code != .cancelled }
    return false
  }

  static let unreachableMessage = "can't reach server \u{2014} on tailscale?"
  static let rejectedMessage = "api token rejected — check settings"
}
