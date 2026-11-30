import Foundation

/// The engine's write clock: port of `nowISO` in
/// the former TypeScript engine's `adapter.ts`. Never the same stamp twice (a
/// burst of writes inside one millisecond still orders), always the JS
/// `toISOString` shape (`2026-11-13T12:00:00.000Z`) so stamps compare as
/// strings with the ones the other apps write.
final class EngineClock: @unchecked Sendable {
  private let lock = NSLock()
  private var last: Int64 = 0
  private let now: () -> Date

  init(now: @escaping () -> Date = Date.init) {
    self.now = now
  }

  /// Epoch milliseconds, like `Date.now()`.
  func nowMs() -> Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded(.down)) }

  func nowISO() -> String {
    lock.lock(); defer { lock.unlock() }
    last = max(nowMs(), last + 1)
    return Timestamps.iso(ms: last)
  }
}

enum Timestamps {
  private static let fractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  private static let whole: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()

  static func iso(ms: Int64) -> String {
    fractional.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
  }

  /// Parses what any raven writer stores: JS `toISOString` (milliseconds) and
  /// Go's RFC 3339 with 0–9 fractional digits and a `Z` or numeric offset.
  static func date(_ iso: String) -> Date? {
    if let date = fractional.date(from: iso) ?? whole.date(from: iso) { return date }
    // ISO8601DateFormatter accepts exactly three fractional digits: trim or pad others.
    guard let dot = iso.firstIndex(of: ".") else { return nil }
    let afterDot = iso.index(after: dot)
    guard let end = iso[afterDot...].firstIndex(where: { !$0.isNumber }) else { return nil }
    let digits = String(iso[afterDot..<end].prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
    return fractional.date(from: iso[..<afterDot] + digits + iso[end...])
  }
}
