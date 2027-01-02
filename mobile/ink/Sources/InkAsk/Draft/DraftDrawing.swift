import Foundation
import InkCore

/// The one page an answer is drawn on: the card's own (card units, origin at the top left of the card's drawing area).
public struct AskPageInfo: Equatable {
  public var id: PageID
  public var size: Vec2
  /// The paper is dark (what the owner sees): the draft's colours are made readable on it.
  public var darkPaper: Bool

  public init(id: PageID, size: Vec2, darkPaper: Bool = false) {
    self.id = id
    self.size = size
    self.darkPaper = darkPaper
  }
}

/// A card's notebook: one page, as wide as the card and as tall as the answer may grow (`AskCardMetrics.maximumHeight`).
public struct AskNotebook: Equatable {
  public var page: AskPageInfo

  public init(page: AskPageInfo) { self.page = page }

  public var pages: [AskPageInfo] { [page] }
}

/// What one draw line left in the draft.
public struct DraftOp: Equatable {
  public let id: String
  public let page: PageID
  public let strokes: [Stroke]
}

/// Told about the draft as it changes (the view that draws it over the page).
public protocol DraftDrawingObserver: AnyObject {
  func draft(_ draft: DraftDrawing, didAdd op: DraftOp)
  /// Ops went out: an undo op of the answer, `clear()`, or `keep` (the strokes are the notebook's now).
  func draft(_ draft: DraftDrawing, didRemove ops: [DraftOp])
}

/// The ink of one ask on a card, held apart from the notebook: the strokes are in no page store, so nothing is saved, synced, lassoed or erased, and
/// nothing of the owner's ink can be changed by an op (the draft never sees it).
///
/// - `applyDraw` (the client's `AskDrawSink`) interprets an op and adds its strokes, and tells the observers per op;
///   an `undo` op removes earlier ops of this draft by their draw id.
/// - `clear()` leaves nothing and closes the draft: a later draw line draws nothing.
public final class DraftDrawing: AskDrawSink {
  /// What a draft may hold (the nodes are 6 MB): an op that would pass either is refused.
  public static let maximumStrokes = 30_000
  public static let maximumNodes = 500_000

  public let observers = ObserverList<DraftDrawingObserver>()
  public private(set) var ops: [DraftOp] = []
  public private(set) var isClosed = false

  public let notebook: AskNotebook
  private let interpreter: OpInterpreter
  private var nextStroke: UInt64 = 1
  private var strokeCount = 0
  private var nodeCount = 0

  public init(notebook: AskNotebook, style: InkStyle = InkStyle()) {
    self.notebook = notebook
    interpreter = OpInterpreter(style: style)
  }

  public var isEmpty: Bool { ops.isEmpty }

  /// The lowest edge of the draft's ink, card units (0 when it has none): what the card's height follows.
  public var bottom: Double { ops.reduce(0) { top, op in op.strokes.reduce(top) { max($0, $1.bounds?.maxY ?? 0) } } }

  // MARK: Draw lines

  /// False when the op drew nothing: it is not one, it is off the page, the draft is full or closed, or its id is on the page already (a reply that starts over). An id
  /// is free again once it was undone: "undo it and draw it better" may use the same one.
  @discardableResult
  public func applyDraw(id: String, op: AskOp) -> Bool {
    guard !isClosed else { return false }
    if case .undo(let ids) = op.shape {
      undo(Set(ids))
      return true
    }
    let page = notebook.page
    guard !ops.contains(where: { $0.id == id }), let output = interpreter.interpret(op, pageSize: page.size, darkPaper: page.darkPaper) else { return false }
    let strokes = makeStrokes(output)
    let nodes = DraftDrawing.nodeCount(strokes)
    guard !strokes.isEmpty, strokeCount + strokes.count <= DraftDrawing.maximumStrokes, nodeCount + nodes <= DraftDrawing.maximumNodes else { return false }
    strokeCount += strokes.count
    nodeCount += nodes
    let added = DraftOp(id: id, page: page.id, strokes: strokes)
    ops.append(added)
    observers.notify { $0.draft(self, didAdd: added) }
    return true
  }

  private func undo(_ ids: Set<String>) {
    let removed = ops.filter { ids.contains($0.id) }
    guard !removed.isEmpty else { return }
    ops.removeAll { ids.contains($0.id) }
    strokeCount -= removed.reduce(0) { $0 + $1.strokes.count }
    nodeCount -= removed.reduce(0) { $0 + DraftDrawing.nodeCount($1.strokes) }
    observers.notify { $0.draft(self, didRemove: removed) }
  }

  private static func nodeCount(_ strokes: [Stroke]) -> Int { strokes.reduce(0) { $0 + $1.nodes.count } }

  private func makeStrokes(_ output: InkOutput) -> [Stroke] {
    var strokes: [Stroke] = []
    for path in output.paths {
      let nodes = StrokeNodeBuilder.nodes(for: path)
      guard !nodes.isEmpty else { continue }
      let stroke = Stroke(id: StrokeID(nextStroke), color: output.color, nodes: nodes)
      nextStroke += 1
      strokes.append(stroke)
    }
    return strokes
  }

  // MARK: Ending

  /// The card is deleted, or the notebook goes: nothing is left.
  public func clear() {
    guard !isClosed else { return }
    let removed = ops
    close()
    if !removed.isEmpty { observers.notify { $0.draft(self, didRemove: removed) } }
  }

  private func close() {
    isClosed = true
    ops = []
  }
}
