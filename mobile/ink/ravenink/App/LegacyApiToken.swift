import Foundation
import Security

/// The api token an earlier version kept in the Keychain. The server is on the tailnet now and nothing reads or sends a token, so the item is deleted at launch.
enum LegacyApiToken {
  static func purge(service: String = "com.twozero.ravenink") {
    SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "api-token"] as CFDictionary)
  }
}
