import Foundation

/// Whether the server answered at all. The apps reach it over the tailnet, so a failure to connect usually means this phone is not on it.
enum ApiReach {
  static func isUnreachable(_ error: Error) -> Bool {
    if let api = error as? ApiError { return api.isNetwork }
    if let url = error as? URLError { return url.code != .cancelled }
    return false
  }

  static let unreachableMessage = "can't reach server \u{2014} on tailscale?"
}
