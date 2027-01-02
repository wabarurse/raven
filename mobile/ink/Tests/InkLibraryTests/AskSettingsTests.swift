import XCTest
@testable import InkLibrary

final class AskSettingsTests: XCTestCase {
  private func defaults() -> UserDefaults {
    let name = "ask-settings-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  func testNothingIsGuessed() {
    let settings = AskSettings(defaults: defaults())
    XCTAssertEqual(settings.address, "")
    XCTAssertNil(settings.baseURL)
    XCTAssertFalse(settings.isSet)
  }

  func testWhatIsTypedBecomesAnAddress() {
    let cases: [(typed: String, url: String?)] = [
      ("https://devserver.tail1234.ts.net:8443", "https://devserver.tail1234.ts.net:8443"),
      ("  https://devserver.tail1234.ts.net:8443/  ", "https://devserver.tail1234.ts.net:8443"),
      ("devserver.tail1234.ts.net:8443", "https://devserver.tail1234.ts.net:8443"),
      ("https://devserver.tail1234.ts.net/orcaxraven", "https://devserver.tail1234.ts.net/orcaxraven"),
      ("  https://devserver.tail1234.ts.net/orcaxraven/ \n", "https://devserver.tail1234.ts.net/orcaxraven"),
      ("http://100.101.102.103:8080", "http://100.101.102.103:8080"),
      ("", nil), ("   ", nil), ("ftp://host", nil), ("https://", nil), ("not an address at all", nil),
    ]
    for item in cases {
      let settings = AskSettings(defaults: defaults())
      settings.address = item.typed
      XCTAssertEqual(settings.baseURL?.absoluteString, item.url, "typed '\(item.typed)'")
    }
  }

  func testATestRunReachesOnlyTheLoopbackFake() {
    let stored = defaults()
    let typed = AskSettings(defaults: stored)
    typed.address = "https://devserver.tail1234.ts.net:8443"
    let cases: [(launch: String?, url: String?)] = [
      (nil, nil),
      ("http://127.0.0.1:8917", "http://127.0.0.1:8917"),
      ("http://localhost:8917", "http://localhost:8917"),
      ("https://devserver.tail1234.ts.net:8443", nil),
      ("http://192.168.1.5:8917", nil),
      ("http://127.0.0.1.evil.example:8917", nil),
    ]
    for item in cases {
      let run = AskSettings(defaults: stored, isTestRun: true, launchAddress: item.launch)
      XCTAssertEqual(run.baseURL?.absoluteString, item.url, "test run, launch \(item.launch ?? "none"): what is stored is never used")
    }
  }

  func testAManualRunAtTheFakeBeatsTheStoredAddressButNotAStrangersHost() {
    let stored = defaults()
    let settings = AskSettings(defaults: stored, launchAddress: "http://127.0.0.1:8917")
    settings.address = "https://devserver.tail1234.ts.net:8443"
    XCTAssertEqual(settings.baseURL?.absoluteString, "http://127.0.0.1:8917")
    let refused = AskSettings(defaults: stored, launchAddress: "https://example.com")
    XCTAssertEqual(refused.baseURL?.absoluteString, "https://devserver.tail1234.ts.net:8443", "a launch address that is not this machine is ignored, the typed one stands")
  }
}
