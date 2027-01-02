import Foundation
import InkCore

/// A page of the notebook as the draft needs to know it.
public struct AskPageInfo: Equatable {
  public var id: PageID
  public var size: Vec2

  public init(id: PageID, size: Vec2) {
    self.id = id
    self.size = size
  }
}

/// Where the op's page numbers lead: the notebook the ask was made in (1-based numbers, as on the wire).
public protocol AskPageDirectory: AnyObject {
  /// The page that was asked about: what an op without a page means.
  var askedPage: Int { get }
  func page(number: Int) -> AskPageInfo?
}

/// What one draw line left in the draft.
public struct DraftOp: Equatable {
  public let id: String
  public let page: PageID
  public let pageNumber: Int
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
/// - `keep(into:)` hands back ONE command that puts every stroke on its page (above the owner's ink) and takes them all off again on
///   undo, whatever number of pages it spans; the draft is empty and closed after it.
/// - `clear()` leaves nothing.
/// After either, the draft is closed: a later draw line is answered "invalid".
public final class DraftDrawing: AskDrawSink {
  public static let maximumStrokes = 30_000

  public let observers = ObserverList<DraftDrawingObserver>()
  public private(set) var ops: [DraftOp] = []
  public private(set) var isClosed = false

  private weak var pages: AskPageDirectory?
  private var interpreter: OpInterpreter
  private var nextStroke: UInt64 = 1
  private var usedIDs = Set<String>()
  private var strokeCount = 0

  /// `pages` is held weakly (the notebook's own model outlives the draft): whoever makes the draft keeps it alive.
  public init(pages: AskPageDirectory, style: InkStyle = InkStyle()) {
    self.pages = pages
    interpreter = OpInterpreter(style: style)
  }

  public var isEmpty: Bool { ops.isEmpty }
  public var style: InkStyle {
    get { interpreter.style }
    set { interpreter.style = newValue }
  }

  /// The draft's strokes on a page, in the order they were drawn (later is on top).
  public func strokes(on page: PageID) -> [Stroke] {
    ops.filter { $0.page == page }.flatMap(\.strokes)
  }

  // MARK: Draw lines

  public func applyDraw(id: String, op: AskOp) -> DrawResult {
    guard !isClosed, usedIDs.insert(id).inserted else { return .failed(id: id, .invalid) }
    if case .undo(let ids) = op.shape { return undo(id: id, ids: ids) }
    let number = op.page ?? pages?.askedPage ?? 1
    guard let page = pages?.page(number: number) else { return .failed(id: id, .outside) }
    switch interpreter.interpret(op, pageSize: page.size) {
    case .failure(let failure):
      return .failed(id: id, failure)
    case .success(let output):
      let strokes = makeStrokes(output)
      guard !strokes.isEmpty, strokeCount + strokes.count <= DraftDrawing.maximumStrokes else { return .failed(id: id, .invalid) }
      strokeCount += strokes.count
      let added = DraftOp(id: id, page: page.id, pageNumber: number, strokes: strokes)
      ops.append(added)
      observers.notify { $0.draft(self, didAdd: added) }
      return .drawn(id: id, bounds: wireBounds(of: strokes, within: page.size))
    }
  }

  private func undo(id: String, ids: [String]) -> DrawResult {
    let wanted = Set(ids)
    let removed = ops.filter { wanted.contains($0.id) }
    guard !removed.isEmpty else { return .drawn(id: id, bounds: WireRect(x: 0, y: 0, w: 0, h: 0)) }
    ops.removeAll { wanted.contains($0.id) }
    strokeCount -= removed.reduce(0) { $0 + $1.strokes.count }
    observers.notify { $0.draft(self, didRemove: removed) }
    let all = removed.flatMap(\.strokes)
    return .drawn(id: id, bounds: wireBounds(of: all, within: nil))
  }

  private func makeStrokes(_ output: InkOutput) -> [Stroke] {
    var strokes: [Stroke] = []
    var group: StrokeID?
    for path in output.paths {
      let nodes = StrokeNodeBuilder.nodes(for: path)
      guard !nodes.isEmpty else { continue }
      let stroke = Stroke(id: StrokeID(nextStroke), color: output.color, nodes: nodes, group: output.unionized ? group : nil)
      nextStroke += 1
      if output.unionized, group == nil { group = stroke.id }
      strokes.append(stroke)
    }
    return strokes
  }

  private func wireBounds(of strokes: [Stroke], within size: Vec2?) -> WireRect {
    var box: Rect?
    for stroke in strokes {
      if let b = stroke.bounds { box = box.map { $0.union(b) } ?? b }
    }
    guard var rect = box else { return WireRect(x: 0, y: 0, w: 0, h: 0) }
    if let size {
      let x0 = max(rect.minX, 0), y0 = max(rect.minY, 0)
      rect = Rect(x: x0, y: y0, width: max(min(rect.maxX, size.x) - x0, 0), height: max(min(rect.maxY, size.y) - y0, 0))
    }
    return WireRect(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height)
  }

  // MARK: Ending

  /// The owner keeps the drawing: one command for the document's undo stack (perform it on the `CommandStack`). Every stroke gets a fresh id
  /// from `store`, so it cannot meet one of the owner's. Nil when there is nothing to keep.
  public func keep(into store: StrokeStore) -> Command? {
    guard !isClosed else { return nil }
    let kept = ops
    close()
    guard !kept.isEmpty else { return nil }
    var renamed: [StrokeID: StrokeID] = [:]
    var byPage: [(page: PageID, strokes: [Stroke])] = []
    for op in kept {
      var strokes: [Stroke] = []
      for stroke in op.strokes {
        let id = store.makeStrokeID()
        renamed[stroke.id] = id
        strokes.append(Stroke(id: id, color: stroke.color, nodes: stroke.nodes, group: renamed[stroke.group]))
      }
      if let at = byPage.firstIndex(where: { $0.page == op.page }) {
        byPage[at].strokes += strokes
      } else {
        byPage.append((op.page, strokes))
      }
    }
    observers.notify { $0.draft(self, didRemove: kept) }
    return AskDrawingCommand(pages: byPage.map { AskDrawingCommand.PageStrokes(page: $0.page, strokes: $0.strokes) })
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
    strokeCount = 0
  }
}

/// A kept drawing as one undo step: the strokes of every page it touched go on top of the page on `apply` (first time and redo) and come off on
/// `revert`. Like any stroke, they are then saved, synced, lassoed and erased.
public final class AskDrawingCommand: Command {
  public struct PageStrokes {
    public let page: PageID
    public let strokes: [Stroke]
  }

  public let name = "ask drawing"
  public let pages: [PageStrokes]

  init(pages: [PageStrokes]) { self.pages = pages }

  public var strokeCount: Int { pages.reduce(0) { $0 + $1.strokes.count } }

  public func apply(in context: CommandContext) {
    for entry in pages { context.store.append(contentsOf: entry.strokes, to: entry.page) }
  }

  public func revert(in context: CommandContext) {
    for entry in pages.reversed() { context.store.remove(Set(entry.strokes.map(\.id)), from: entry.page) }
  }
}
