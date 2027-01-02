#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore

/// The answers of a question bar that are not decided yet: one draft per ask (each sees the notebook as it was when that ask was sent), each with its
/// playback (the pen speed) and its picture over the page. `keepDrafts()` puts them all in the notebook as one undo step, `clearDrafts()` drops them;
/// nothing else ever does. Held here, strongly, until then: the client and the playback hold only what they need for a run.
@MainActor
final class AskDraftStack: AskDraftHost {
  struct Entry {
    let draft: DraftDrawing
    let playback: DraftPlayback
    let display: AskDraftDisplay
    /// The notebook as it was when this ask was sent: what its page numbers mean.
    let notebook: AskNotebook
  }

  private(set) var entries: [Entry] = []
  /// The store the renderer draws over the pages.
  let store: StrokeStore
  private let strokes: StrokeStore
  private let commands: CommandStack
  private let pages: () -> [AskPageInfo]
  private let askedPage: () -> Int
  private let style: () -> InkStyle
  private let clock: PlaybackClock
  /// Something is drawing or waiting to be drawn: the frame loop must keep running.
  private(set) var isBusy = false
  var onReveal: (([(page: PageID, box: Rect)]) -> Void)?
  var onChange: (() -> Void)?

  init(store: StrokeStore, strokes: StrokeStore, commands: CommandStack, clock: PlaybackClock = SystemPlaybackClock(),
       pages: @escaping () -> [AskPageInfo], askedPage: @escaping () -> Int, style: @escaping () -> InkStyle) {
    self.store = store
    self.strokes = strokes
    self.commands = commands
    self.clock = clock
    self.pages = pages
    self.askedPage = askedPage
    self.style = style
  }

  /// The notebook as the newest draft saw it (the request of that ask says the same).
  var newestNotebook: AskNotebook? { entries.last?.notebook }

  /// The notebook the draft `sink` was made for.
  func notebook(for sink: AskDrawSink) -> AskNotebook? { entries.first { $0.draft === sink }?.notebook }

  func beginDraft() -> AskDrawSink {
    let notebook = AskNotebook(pages: pages(), askedPage: askedPage())
    let draft = DraftDrawing(notebook: notebook, style: style())
    let playback = DraftPlayback(draft: draft, clock: clock)
    let dark = Set(notebook.pages.filter(\.darkPaper).map(\.id))
    let display = AskDraftDisplay(store: store) { dark.contains($0) }
    display.onReveal = { [weak self] boxes in self?.onReveal?(boxes) }
    display.onBusyChange = { [weak self] _ in self?.refreshBusy() }
    playback.observers.add(display)
    entries.append(Entry(draft: draft, playback: playback, display: display, notebook: notebook))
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

  @discardableResult
  func keepDrafts() -> Bool {
    let existing = Set(pages().map(\.id))
    let kept = entries
    entries = []
    let commandsToRun = kept.compactMap { $0.draft.keep(into: strokes, existing: existing) }
    refreshBusy()
    onChange?()
    guard !commandsToRun.isEmpty else { return false }
    commands.perform(commandsToRun.count == 1 ? commandsToRun[0] : AskCompositeCommand(commandsToRun))
    return true
  }

  func clearDrafts() {
    let cleared = entries
    entries = []
    for entry in cleared { entry.draft.clear() }
    refreshBusy()
    onChange?()
  }

  /// One frame of the pen: every draft's playback moves by the time since the last frame.
  func tick() {
    for entry in entries { entry.playback.tick() }
    refreshBusy()
  }

  /// Shows what is left at once (the owner asked, or a test).
  func finishNow() {
    for entry in entries { entry.playback.finishNow() }
    refreshBusy()
  }

  private func refreshBusy() {
    let busy = entries.contains { $0.playback.isBusy }
    guard busy != isBusy else { return }
    isBusy = busy
    // Something to draw and a frame loop that sleeps: wake it (nothing else changes on the page until the pen has moved).
    if busy { onChange?() }
  }
}
#endif
