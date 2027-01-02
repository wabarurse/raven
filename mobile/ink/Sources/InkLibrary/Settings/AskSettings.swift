import Foundation
import InkCore

public protocol AskSettingsObserver: AnyObject {
  func askSettingsDidChange(_ settings: AskSettings)
}

/// Where orca listens, for "ask" (a preference in UserDefaults): the owner's own devserver on the tailnet. **Empty by default**: no address is guessed,
/// and nothing is sent anywhere until one is typed. No key and no login: who may reach it is the tailnet.
///
/// A launch address (`-RAVENINK_FAKE_ORCA`, the loopback test server) wins over what is stored and is accepted only when its host is this machine,
/// so a test run, or a manual run pointed at the fake, can never reach any other host. A test run has no other address at all: whatever is stored
/// is ignored and nothing is stored.
public final class AskSettings {
  public let observers = ObserverList<AskSettingsObserver>()
  private let defaults: UserDefaults
  private let key = "ravenink.askURL"
  private let isTestRun: Bool
  private let launchURL: URL?

  public init(defaults: UserDefaults = .standard, isTestRun: Bool = false, launchAddress: String? = nil) {
    self.defaults = defaults
    self.isTestRun = isTestRun
    launchURL = launchAddress.flatMap(Self.loopbackURL)
  }

  /// The address as typed ("" when none).
  public var address: String {
    get { defaults.string(forKey: key) ?? "" }
    set {
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(trimmed, forKey: key) }
      observers.notify { $0.askSettingsDidChange(self) }
    }
  }

  /// The base URL ask talks to, or nil when there is none to use (no address, or one that is no address).
  public var baseURL: URL? {
    if let launchURL { return launchURL }
    if isTestRun { return nil }
    return Self.url(from: address)
  }

  public var isSet: Bool { baseURL != nil }

  /// Where the fake server is pinned by a launch argument (shown in settings of a test run).
  public var isPinnedToLaunchAddress: Bool { launchURL != nil }

  /// What was typed as a URL: `https://` is assumed when no scheme is typed; only http and https with a host count; no trailing slash.
  public static func url(from text: String) -> URL? {
    var typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.isEmpty else { return nil }
    if !typed.contains("://") { typed = "https://" + typed }
    while typed.hasSuffix("/") { typed.removeLast() }
    guard let url = URL(string: typed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
    return url
  }

  /// The launch address when (and only when) it is on this machine.
  static func loopbackURL(_ text: String) -> URL? {
    guard let url = url(from: text), let host = url.host?.lowercased() else { return nil }
    return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) ? url : nil
  }
}
