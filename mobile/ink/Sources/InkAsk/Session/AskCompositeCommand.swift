import Foundation
import InkCore

/// Several kept drafts (an answer and the follow-ups after it) as ONE step of the undo stack: one undo takes all of it off, one redo puts all of it back.
public final class AskCompositeCommand: Command {
  public let name = "ask drawing"
  public let parts: [Command]

  public init(_ parts: [Command]) { self.parts = parts }

  public func apply(in context: CommandContext) {
    for part in parts { part.apply(in: context) }
  }

  public func revert(in context: CommandContext) {
    for part in parts.reversed() { part.revert(in: context) }
  }
}
