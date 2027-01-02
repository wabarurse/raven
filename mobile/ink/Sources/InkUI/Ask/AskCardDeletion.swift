#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore

/// A card's deletion as one undo step: it goes when performed (and when redone), and comes back as it was (its answers drawn again, a follow-up possible) when undone.
/// It holds the card as plain values and the controller weakly: a notebook that is closed takes its undo stack with it.
struct AskCardDeletion: Command {
  let name = "delete ask card"
  let card: AskCardSnapshot
  private weak var controller: AskController?

  init(card: AskCardSnapshot, controller: AskController) {
    self.card = card
    self.controller = controller
  }

  func apply(in context: CommandContext) {
    MainActor.assumeIsolated { controller?.remove(cardID: card.record.id) }
  }

  func revert(in context: CommandContext) {
    MainActor.assumeIsolated { controller?.restore(card) }
  }
}

/// Everything a deleted card needs to come back: its values, the paper it was on and the outline that was lassoed.
struct AskCardSnapshot {
  var record: AskCardRecord
  var paper: RGBA
  var outline: [Vec2]
}
#endif
