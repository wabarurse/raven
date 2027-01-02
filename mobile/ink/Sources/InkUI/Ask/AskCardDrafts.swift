#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore

/// The answers of one card: one draft per ask (an answer and its follow-ups; each is drawn below the one before, the agent being told how far down they reach),
/// each with its playback (the pen speed) and its picture on the card's store. Held here, strongly, until the card goes: the client and the playback hold only what
/// they need for a run.
@MainActor
final class AskCardDrafts: AskDraftHost {
  struct Entry {
    let draft: DraftDrawing
    let playback: DraftPlayback
    let display: AskDraftDisplay
  }

  private(set) var entries: [Entry] = []
  /// The card's ink: what its renderer draws over its paper.
  let store = StrokeStore()
  /// The card's one page.
  let notebook: AskNotebook
  private let style: () -> InkStyle
  private let clock: PlaybackClock
  /// Something is drawing or waiting to be drawn: the frame loop must keep running.
  private(set) var isBusy = false
  /// How far down the ink that is drawn (or being drawn) reaches, card units: the card's height follows it.
  private(set) var shownBottom = 0.0
  var onChange: (() -> Void)?

  init(notebook: AskNotebook, clock: PlaybackClock = SystemPlaybackClock(), style: @escaping () -> InkStyle) {
    self.notebook = notebook
    self.clock = clock
    self.style = style
  }

  /// How far down the answers accepted so far reach, drawn or waiting: what the next question says is used.
  var usedHeight: Double { entries.reduce(0) { max($0, $1.draft.bottom) } }

  func beginDraft() -> AskDrawSink {
    let draft = DraftDrawing(notebook: notebook, style: style())
    let playback = DraftPlayback(draft: draft, clock: clock)
    let display = AskDraftDisplay(store: store)
    display.onReveal = { [weak self] bottom in
      guard let self, bottom > self.shownBottom else { return }
      self.shownBottom = bottom
      self.onChange?()
    }
    display.onBusyChange = { [weak self] _ in self?.refreshBusy() }
    playback.observers.add(display)
    entries.append(Entry(draft: draft, playback: playback, display: display))
    return draft
  }

  func discardDraft(_ sink: AskDrawSink) {
    guard let at = entries.firstIndex(where: { $0.draft === sink }) else { return }
    let gone = entries.remove(at: at)
    gone.draft.clear()
    refreshBusy()
    onChange?()
  }

  var draftHasInk: Bool { entries.contains { !$0.draft.isEmpty } }

  func clearDrafts() {
    let cleared = entries
    entries = []
    for entry in cleared { entry.draft.clear() }
    refreshBusy()
    onChange?()
  }

  /// The drawing of an answer that was received earlier, all at once (a card that came back).
  func showAtOnce() {
    for entry in entries { entry.playback.finishNow() }
    refreshBusy()
  }

  /// One frame of the pen: every playback moves by the time since the last frame.
  func tick() {
    for entry in entries { entry.playback.tick() }
    refreshBusy()
  }

  private func refreshBusy() {
    let busy = entries.contains { $0.playback.isBusy }
    guard busy != isBusy else { return }
    isBusy = busy
    if busy { onChange?() }
  }

  /// What the test readout says: strokes accepted, strokes shown, strokes waiting.
  var counts: (accepted: Int, shown: Int, pending: Int) {
    (entries.reduce(0) { $0 + $1.draft.ops.reduce(0) { $0 + $1.strokes.count } }, store.totalStrokeCount, entries.reduce(0) { $0 + $1.playback.pendingStrokeCount })
  }
}
#endif
