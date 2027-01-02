#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore

/// One card on the screen: its plain values (`AskCardRecord`), the conversation with orca (`AskSession`), the drawing of its answers (`AskCardDrafts`) and how tall it is.
/// The views draw it (`AskCardView`); this object has no view of its own, and nothing here touches the page the card sits on.
@MainActor
final class AskCard {
  var record: AskCardRecord
  let session: AskSession
  let drafts: AskCardDrafts
  let builder: AskRequestBuilder
  /// The paper the card is drawn on (the asked page's, what the owner sees), so the answer's colours can be read on it.
  let paper: RGBA
  /// The lasso that was drawn, page units (the mark on the page while the bar is on this card).
  let outline: [Vec2]
  private(set) var height: Double
  /// The card's content changed (size, ink, status): the view draws it again.
  var onChange: (() -> Void)?

  init(record: AskCardRecord, paper: RGBA, outline: [Vec2], session: AskSession, drafts: AskCardDrafts, builder: AskRequestBuilder) {
    self.record = record
    self.paper = paper
    self.outline = outline
    self.session = session
    self.drafts = drafts
    self.builder = builder
    height = AskCardMetrics.minimumHeight
  }

  var id: UUID { record.id }

  /// The card as plain values right now: the questions and the answers so far, a running one included (what a deleted card's undo needs).
  var snapshot: AskCardRecord {
    var copy = record
    let turns = session.transcript
    copy.questions = turns.map(\.question)
    copy.answers = turns.map(\.answer)
    return copy
  }

  /// Grows the card to hold ink down to `bottom` (card units); it never shrinks while it is on screen.
  func grow(toInkBottom bottom: Double) {
    let wanted = AskCardMetrics.height(inkBottom: bottom)
    guard wanted > height + 0.01 else { return }
    height = wanted
    onChange?()
  }

  /// The drawing area on its page, page units.
  var frame: Rect { record.frame(height: height) }

  var isRunning: Bool { session.state.stage.isRunning }

  /// The name shown in the header: who answers, else just "ask".
  var title: String { session.state.bubble ?? "ask" }

  /// The one short line under the drawing: what is going on, the agent's rare text, or what went wrong.
  var status: String? {
    switch session.state.stage {
    case .closed, .composing: return nil
    case .working: return "thinking…"
    case .drawing, .answered: return session.state.textLine
    case .failed(let problem): return problem.message
    }
  }

  /// What the VoiceOver user hears of the card: the question, and how far the answer is.
  var spokenSummary: String {
    let question = session.transcript.last?.question ?? session.state.question
    let head = question.isEmpty ? "ask card" : "ask card: \(question)"
    switch session.state.stage {
    case .working: return head + ", thinking"
    case .drawing: return head + ", drawing"
    case .failed(let problem): return head + ", " + problem.message
    case .closed, .composing, .answered: return head + (session.state.textLine.map { ", " + $0 } ?? "")
    }
  }
}
#endif
