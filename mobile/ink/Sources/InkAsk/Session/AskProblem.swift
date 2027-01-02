import Foundation

/// What went wrong, in words for the person who asked: short, human, no codes. Every problem keeps the typed question and offers "try again".
public enum AskProblem: Error, Equatable {
  /// No address is set (Ask opens Settings before this can happen; kept for a settings change in between).
  case noAddress
  /// The server could not be reached, even after the client's retries.
  case unreachable
  /// 403: this device's Tailscale login is not allowed.
  case notAllowed
  /// The connection broke or went silent before the end: what was drawn is kept, the question can be asked again.
  case dropped
  /// The server's own reason (busy, already answering this conversation, an error in the stream), as it sent it.
  case said(String)
  /// The selection could not be pictured, or the picture would not fit the limits.
  case selection(String)

  public init(_ failure: AskFailure) {
    switch failure {
    case .unreachable: self = .unreachable
    case .dropped: self = .dropped
    case .rejected(let status, let message):
      self = status == 403 ? .notAllowed : .said(message.isEmpty ? "orca said no (\(status))" : message)
    case .agent(let message): self = .said(message.isEmpty ? "orca could not answer" : message)
    case .invalidRequest: self = .selection("that area is too big to send")
    }
  }

  public var message: String {
    switch self {
    case .noAddress: return "set orca's address in settings first"
    case .unreachable: return "can't reach orca — on tailscale?"
    case .notAllowed: return "not allowed from this device"
    case .dropped: return "the answer stopped early"
    case .said(let text): return Self.oneLine(text)
    case .selection(let text): return text
    }
  }

  /// The server's words cut to one short line.
  static func oneLine(_ text: String) -> String {
    let flat = text.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? text
    let trimmed = flat.trimmingCharacters(in: .whitespaces)
    return trimmed.count > 140 ? String(trimmed.prefix(139)) + "…" : trimmed
  }
}
