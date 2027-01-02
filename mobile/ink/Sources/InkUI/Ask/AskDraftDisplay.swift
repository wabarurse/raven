#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore

/// Shows one ask's drawing on its card: what the playback finishes becomes ink of the card's own store (the card's renderer draws that store over the card's
/// paper), and the stroke being drawn is that store's live stroke, rewritten every frame from its own small buffer. Nothing here is the notebook's: no save,
/// no sync, no lasso, no eraser; the page under the card is never touched.
final class AskDraftDisplay: DraftPlaybackObserver {
  private let store: StrokeStore
  /// The draft's stroke ids are the draft's own (every draft starts at 1): the store gets ids of its own, so the drafts of a card (an answer and its follow-ups) share one store.
  private var displayed: [StrokeID: (page: PageID, shown: StrokeID)] = [:]
  private var liveShown: StrokeID?
  /// Told how far down the ink reaches, card units, as strokes are finished or grow: the card's height follows it.
  var onReveal: ((_ bottom: Double) -> Void)?
  var onBusyChange: ((Bool) -> Void)?

  init(store: StrokeStore) { self.store = store }

  private func shownID(of id: StrokeID, on page: PageID) -> StrokeID {
    if let known = displayed[id] { return known.shown }
    let made = store.makeStrokeID()
    displayed[id] = (page, made)
    return made
  }

  private func shown(_ play: PlayedStroke) -> Stroke {
    let stroke = play.stroke
    return Stroke(id: shownID(of: stroke.id, on: play.page), color: stroke.color, nodes: stroke.nodes, group: shownID(of: stroke.group, on: play.page))
  }

  func playback(_ playback: DraftPlayback, didReveal strokes: [PlayedStroke]) {
    guard !strokes.isEmpty else { return }
    if let live = store.live, strokes.contains(where: { shownID(of: $0.stroke.id, on: $0.page) == live.id }) { store.clearLive() }
    var bottom = 0.0
    for play in strokes {
      store.append(shown(play), to: play.page)
      bottom = max(bottom, play.stroke.bounds?.maxY ?? 0)
    }
    onReveal?(bottom)
  }

  func playback(_ playback: DraftPlayback, didGrow stroke: PlayedStroke?) {
    guard let stroke else {
      if liveShown != nil { liveShown = nil; store.clearLive() }
      return
    }
    let id = shownID(of: stroke.stroke.id, on: stroke.page)
    liveShown = id
    store.setLive(page: stroke.page, id: id, color: stroke.stroke.color, nodes: stroke.stroke.nodes)
    onReveal?(stroke.stroke.nodes.reduce(0) { max($0, Double($1.y + $1.r)) })
  }

  func playback(_ playback: DraftPlayback, didRemove ids: [StrokeID]) {
    var byPage: [PageID: Set<StrokeID>] = [:]
    for id in ids {
      guard let known = displayed.removeValue(forKey: id) else { continue }
      if store.live?.id == known.shown { store.clearLive(); liveShown = nil }
      byPage[known.page, default: []].insert(known.shown)
    }
    for (page, shown) in byPage { store.remove(shown, from: page) }
  }

  func playback(_ playback: DraftPlayback, didChangeBusy isBusy: Bool) { onBusyChange?(isBusy) }
}
#endif
