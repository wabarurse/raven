import Foundation

/// Tests must never reach a real server (a 2026-11-17 manual run hit
/// production and got a 401). Under XCTest — the unit-test host or a UI-test
/// launch (`-RAVENH_UI_TEST 1`) — every request the app makes goes through
/// `check`, and one to anything but loopback or the mock `*.test` host crashes
/// the run with `RAVENH_NETWORK_VIOLATION`, so the test fails loudly instead of
/// talking to the internet. A normal launch is never affected.
enum NetworkGuard {
  /// Hosts a test may talk to: loopback and the reserved `.test` TLD
  /// (RFC 2606) the in-process `MockServer` answers for.
  static func isAllowedInTests(_ url: URL?) -> Bool {
    guard let url else { return false }
    if url.isFileURL { return true }
    guard let host = url.host?.lowercased() else { return false }
    return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]" || host.hasSuffix(".test")
  }

  static var active: Bool { AppConfig.isUnitTestHost || AppConfig.isUITest }

  /// Called before every API / blob request.
  static func check(_ url: URL?) {
    guard active, !isAllowedInTests(url) else { return }
    let message = "RAVENH_NETWORK_VIOLATION: a test run tried to reach \(url?.absoluteString ?? "nil") — pin a loopback server (RAVEN_TEST_API_URL)"
    NSLog("%@", message)
    fatalError(message)
  }
}
