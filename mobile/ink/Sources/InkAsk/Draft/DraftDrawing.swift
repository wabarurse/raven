import Foundation
import InkCore

/// A page of the notebook as the draft needs to know it.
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

/// The notebook as it was when the question was asked: what the page numbers of the answer mean, whatever the owner adds, moves or deletes meanwhile.
public struct AskNotebook: Equatable {
  /// In the notebook's order: page number n (1-based, as on the wire) is `pages[n - 1]`.
  public var pages: [AskPageInfo]
  /// The number of the page that was asked about: what an op without a page means.
  public var askedPage: Int

  public init(pages: [AskPageInfo], askedPage: Int) {
    self.pages = pages
    self.askedPage = askedPage
  }

  public func page(number: Int) -> AskPageInfo? { number >= 1 && number <= pages.count ? pages[number - 1] : nil }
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

/// The ink of one ask, held apart from the notebook: the strokes are in no store, so nothing is saved, synced, lassoed or erased before
/// the owner keeps them, and nothing of the owner's ink can be changed by an op (the draft never sees it).
///
/// - `applyDraw` (the client's `AskDrawSink`) interprets an op and adds its strokes, and tells the observers per op;
///   an `undo` op removes earlier ops of this draft by their draw id.
/// - `keep(into:existing:)` hands back ONE command that puts every stroke on its page (above the owner's ink) and takes them all off again on
///   undo, whatever number of pages it spans; the draft is empty and closed after it.
/// - `clear()` leaves nothing.
/// After either, the draft is closed: a later draw line draws nothing.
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

  /// The draft's strokes on a page, in the order they were drawn (later is on top).
  public func strokes(on page: PageID) -> [Stroke] {
    ops.filter { $0.page == page }.flatMap(\.strokes)
  }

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
    guard !ops.contains(where: { $0.id == id }), let page = notebook.page(number: op.page ?? notebook.askedPage),
          let output = interpreter.interpret(op, pageSize: page.size, darkPaper: page.darkPaper) else { return false }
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

  /// The owner keeps the drawing: one command for the document's undo stack (perform it on the `CommandStack`). Every stroke gets a fresh id
  /// from `store`, so it cannot meet one of the owner's. `existing` is the pages
  /// the notebook has now: what was drawn on a page deleted meanwhile is dropped (it would be ink, and an undo step, that nobody can see). Nil when nothing is left to keep.
  public func keep(into store: StrokeStore, existing: Set<PageID>) -> AskDrawingCommand? {
    guard !isClosed else { return nil }
    let kept = ops
    close()
    guard !kept.isEmpty else { return nil }
    observers.notify { $0.draft(self, didRemove: kept) }
    var byPage: [(page: PageID, strokes: [Stroke])] = []
    for op in kept where existing.contains(op.page) {
      let strokes = op.strokes.map { Stroke(id: store.makeStrokeID(), color: $0.color, nodes: $0.nodes) }
      if let at = byPage.firstIndex(where: { $0.page == op.page }) {
        byPage[at].strokes += strokes
      } else {
        byPage.append((op.page, strokes))
      }
    }
    return byPage.isEmpty ? nil : AskDrawingCommand(pages: byPage)
  }

  /// The owner throws the drawing away.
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

/// A kept drawing as one undo step: the strokes of every page it touched go on top of the page on `apply` (first time and redo) and come off on
/// `revert`. Like any stroke, they are then saved, synced, lassoed and erased.
public struct AskDrawingCommand: Command {
  public let name = "ask drawing"
  public let pages: [(page: PageID, strokes: [Stroke])]

  /// The pages of several drafts one after another are still one step (an answer and its follow-ups).
  public init(pages: [(page: PageID, strokes: [Stroke])]) { self.pages = pages }

  public func apply(in context: CommandContext) {
    for entry in pages { context.store.append(contentsOf: entry.strokes, to: entry.page) }
  }

  public func revert(in context: CommandContext) {
    for entry in pages.reversed() { context.store.remove(Set(entry.strokes.map(\.id)), from: entry.page) }
  }
}
