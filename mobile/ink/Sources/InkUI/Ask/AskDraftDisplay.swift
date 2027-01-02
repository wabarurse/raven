#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore

/// Shows one draft over the page: what the playback finishes becomes ink of a store of its own (the renderer draws that store over every page's ink,
/// through buffers of its own, so the page's ink is never rebuilt for the answer), and the stroke being drawn is that store's live stroke, rewritten
/// every frame from its own small buffer. Nothing here is the notebook's: no save, no sync, no lasso, no eraser, no undo.
///
/// The draft's ink looks a little different from the owner's until it is decided: a bit lighter (`opacity`). The strokes that are kept are the draft's
/// own, at full strength: only this picture of them is dimmed.
final class AskDraftDisplay: DraftPlaybackObserver {
  static let opacity = 0.78

  private let store: StrokeStore
  /// The draft's stroke ids are the draft's own (every draft starts at 1): the store gets ids of its own, so several drafts share one store.
  private var displayed: [StrokeID: (page: PageID, shown: StrokeID)] = [:]
  private var liveShown: StrokeID?
  /// Told, with the boxes of what was just finished (page, box in page units): the off-view hint follows the newest ink.
  var onReveal: (([(page: PageID, box: Rect)]) -> Void)?
  var onBusyChange: ((Bool) -> Void)?

  init(store: StrokeStore) { self.store = store }

  /// The colour the draft's ink is shown in.
  static func dimmed(_ color: InkColor) -> InkColor {
    InkColor(r: color.red, g: color.green, b: color.blue, a: UInt8((Double(color.alpha) * opacity).rounded()))
  }

  private func shownID(of id: StrokeID, on page: PageID) -> StrokeID {
    if let known = displayed[id] { return known.shown }
    let made = store.makeStrokeID()
    displayed[id] = (page, made)
    return made
  }

  private func shown(_ play: PlayedStroke) -> Stroke {
    let stroke = play.stroke
    let group = stroke.group.map { shownID(of: $0, on: play.page) }
    return Stroke(id: shownID(of: stroke.id, on: play.page), color: Self.dimmed(stroke.color), nodes: stroke.nodes, group: group)
  }

  func playback(_ playback: DraftPlayback, didReveal strokes: [PlayedStroke]) {
    guard !strokes.isEmpty else { return }
    if let live = store.live, strokes.contains(where: { shownID(of: $0.stroke.id, on: $0.page) == live.id }) { store.clearLive() }
    var runs: [(page: PageID, strokes: [Stroke])] = []
    var boxes: [(page: PageID, box: Rect)] = []
    for play in strokes {
      let stroke = shown(play)
      if let last = runs.last, last.page == play.page { runs[runs.count - 1].strokes.append(stroke) } else { runs.append((play.page, [stroke])) }
      if let box = stroke.bounds { boxes.append((play.page, box)) }
    }
    for run in runs { store.append(contentsOf: run.strokes, to: run.page) }
    onReveal?(boxes)
  }

  func playback(_ playback: DraftPlayback, didGrow stroke: PlayedStroke?) {
    guard let stroke else {
      if liveShown != nil { liveShown = nil; store.clearLive() }
      return
    }
    let id = shownID(of: stroke.stroke.id, on: stroke.page)
    liveShown = id
    store.setLive(page: stroke.page, id: id, color: Self.dimmed(stroke.stroke.color), nodes: stroke.stroke.nodes)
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
