#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore

/// Shows one draft over the page: what the playback finishes becomes ink of a store of its own (the renderer draws that store over every page's ink,
/// through buffers of its own, so the page's ink is never rebuilt for the answer), and the stroke being drawn is that store's live stroke, rewritten
/// every frame from its own small buffer. Nothing here is the notebook's: no save, no sync, no lasso, no eraser, no undo.
///
/// The draft's ink looks a little different from the owner's until it is decided: a little closer to the paper (`fade`: 15 % of the paper's colour mixed
/// in; opaque, so strokes that overlap at a joint do not darken there on a GPU that cannot union them). The strokes that are kept are the draft's own, at
/// full strength: only this picture of them is faded. A see-through stroke (a highlight) is shown as it is.
final class AskDraftDisplay: DraftPlaybackObserver {
  static let fade = 0.15

  private let store: StrokeStore
  /// Whether a page's paper is dark.
  private let darkPaper: (PageID) -> Bool
  /// The draft's stroke ids are the draft's own (every draft starts at 1): the store gets ids of its own, so several drafts share one store.
  private var displayed: [StrokeID: (page: PageID, shown: StrokeID)] = [:]
  private var liveShown: StrokeID?
  /// Told, with the boxes of what was just finished (page, box in page units): the off-view hint follows the newest ink.
  var onReveal: (([(page: PageID, box: Rect)]) -> Void)?
  var onBusyChange: ((Bool) -> Void)?

  init(store: StrokeStore, darkPaper: @escaping (PageID) -> Bool) {
    self.store = store
    self.darkPaper = darkPaper
  }

  /// The colour the draft's ink is shown in, on paper of the given brightness (dark: 0x2A, light: 0xFF).
  static func faded(_ color: InkColor, paperIsDark: Bool) -> InkColor {
    guard color.alpha == 255 else { return color }
    let paper = paperIsDark ? 0x2A : 0xFF
    func mix(_ v: UInt8) -> UInt8 { UInt8((Double(v) * (1 - fade) + Double(paper) * fade).rounded()) }
    return InkColor(r: mix(color.red), g: mix(color.green), b: mix(color.blue))
  }

  private func shownID(of id: StrokeID, on page: PageID) -> StrokeID {
    if let known = displayed[id] { return known.shown }
    let made = store.makeStrokeID()
    displayed[id] = (page, made)
    return made
  }

  private func shown(_ play: PlayedStroke) -> Stroke {
    let stroke = play.stroke
    let group = shownID(of: stroke.group, on: play.page)
    return Stroke(id: shownID(of: stroke.id, on: play.page), color: Self.faded(stroke.color, paperIsDark: darkPaper(play.page)), nodes: stroke.nodes, group: group)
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
    store.setLive(page: stroke.page, id: id, color: Self.faded(stroke.stroke.color, paperIsDark: darkPaper(stroke.page)), nodes: stroke.stroke.nodes)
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
