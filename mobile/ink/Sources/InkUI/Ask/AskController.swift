#if canImport(UIKit)
import UIKit
import InkAsk
import InkCore
import InkRender

/// What the question bar needs to know of the drawing while it is not in view.
public protocol AskControllerObserver: AnyObject {
  /// The hint for a drawing that is on another page or outside the view changed (nil: none is due).
  func askController(_ controller: AskController, didChangeHint hint: OffViewHint?)
}

/// "Ask" on one open notebook: the lassoed area (marked on the page), the session with orca (`AskSession`), the drafts that hold the answer
/// (`AskDraftStack`, drawn over the page through their own store), the pictures for the agent and the hint that leads to a drawing out of view.
/// The notebook screen owns one; the app's question bar (SwiftUI) drives and shows the session, the screen gives it the frames.
///
/// Lifetime: this object holds everything the client and the playback only point at (the page snapshot, the sink, the picture provider); it lives
/// and dies with the notebook screen, and `close()` (the bar's close, or the screen going away) ends the ask, clears the drafts and lets go.
@MainActor
public final class AskController: AskSessionObserver {
  public let observers = ObserverList<AskControllerObserver>()
  /// The bar's state machine.
  public private(set) var session: AskSession!
  /// The last drawing that is out of view, with the way to it (nil while the answer is in view or nothing is drawn).
  public private(set) var hint: OffViewHint?
  /// Ask was picked and no address is set: the app opens Settings with a note.
  public var onNeedsAddress: (() -> Void)?
  /// Where orca listens; nil when no address is set.
  public var baseURL: () -> URL? = { nil }
  /// The open notebook's identity for the request.
  public var notebook: () -> (id: String, title: String) = { ("", "Notebook") }
  /// The network of an ask (the URLSession one; a test may hand its own).
  public var makeTransport: (URL) -> AskTransport = { URLSessionAskTransport(baseURL: $0) }

  /// The store the renderer draws over the pages (the draft ink).
  public var draftStore: StrokeStore { stack.store }

  private let document: InkCore.Document
  private let selection: SelectionController
  private let layout: () -> NotebookLayout
  private let camera: () -> Camera
  private let storage: NotebookStorage?
  private let assets: AssetStore
  private let flush: NotebookPageImages.Flush
  private let wake: () -> Void
  private let stack: AskDraftStack
  private let builder: AskRequestBuilder
  private let previewer = NotebookPageImages.PreviewerBox()
  private let mark = AskAreaMarkView()
  private var ticks = 0
  private var lastDrawing: (page: PageID, box: Rect)?
  private var markedCamera: Camera?
  private var markedLayout: NotebookLayout?

  init(store: StrokeStore, context: InkNotebookContext, selection: SelectionController, pen: PenConfigurationStore, layout: @escaping () -> NotebookLayout, camera: @escaping () -> Camera,
       picture: @escaping (PageID, Rect, Double) -> NotebookRenderer.PendingImage?, flush: @escaping NotebookPageImages.Flush, wake: @escaping () -> Void) {
    document = context.document
    self.selection = selection
    self.layout = layout
    self.camera = camera
    storage = context.storage
    assets = context.assets
    self.flush = flush
    self.wake = wake
    let document = context.document
    weak var weakSelf: AskController?
    stack = AskDraftStack(
      store: store, strokes: context.strokes, commands: context.commands,
      pages: { document.pages.map { AskPageInfo(id: $0.id, size: $0.size, darkPaper: $0.paper.fill.luminance < 0.5) } },
      askedPage: { weakSelf.flatMap { controller in controller.builder.area.flatMap { area in document.pages.firstIndex { $0.id == area.page } }.map { $0 + 1 } } ?? 1 },
      style: { InkStyle(penWidth: min(max(pen.configuration.thickness, 1.5), 4)) })
    builder = AskRequestBuilder(
      strokes: context.strokes, images: context.images, pen: pen,
      notebook: { weakSelf?.notebook() ?? ("", "Notebook") }, snapshot: { weakSelf?.stack.newestNotebook }, submitPicture: picture)
    weakSelf = self
    session = AskSession(requests: builder, drafts: stack) { [weak self] sink in self?.makeClient(sink: sink) }
    session.observers.add(self)
    stack.onReveal = { [weak self] boxes in self?.revealed(boxes) }
    stack.onChange = { [weak self] in self?.wake() }
  }

  public func askSession(_ session: AskSession, didChange state: AskSessionState) { sessionChanged(state) }

  /// The mark over the page goes into the screen's view.
  func install(in container: UIView) {
    mark.frame = container.bounds
    mark.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    container.addSubview(mark)
  }

  // MARK: Asking

  public var isOpen: Bool { session.state.stage != .closed }

  /// "Ask" was picked in the lasso's menu: the selected area is marked (the lasso lets go of it: it is his to draw on again) and the bar opens; with no
  /// address set the app is asked to open Settings instead.
  public func beginFromSelection() {
    guard baseURL() != nil else {
      onNeedsAddress?()
      return
    }
    guard let current = selection.selection else { return }
    if session.state.stage.isRunning { return }
    builder.area = AskRequestBuilder.Area(page: current.page, outline: current.outline, box: current.area)
    selection.clear()
    markedCamera = nil
    refreshMark()
    session.open()
    wake()
  }

  /// The question bar on an area of page 1, as if it had been lassoed (a launch flag for UI tests and screenshots).
  func beginOnFirstPage(area rect: Rect) {
    guard baseURL() != nil, let page = document.pages.first else { return }
    let outline = [Vec2(rect.minX, rect.minY), Vec2(rect.maxX, rect.minY), Vec2(rect.maxX, rect.maxY), Vec2(rect.minX, rect.maxY)]
    builder.area = AskRequestBuilder.Area(page: page.id, outline: outline, box: rect)
    markedCamera = nil
    refreshMark()
    session.open()
    wake()
  }

  /// The bar's close, or the notebook going away: the ask is cancelled, every draft is cleared (nothing is kept), the mark and the hint go.
  public func close() {
    session.close()
    finishClosing()
  }

  private func makeClient(sink: AskDrawSink) -> AskClient? {
    guard let url = baseURL() else { return nil }
    let document = document
    // The pictures the agent asks for are numbered by the notebook as it is now, the one the draft of this ask is made from.
    let provider = NotebookPageImages(
      notebook: stack.notebook(for: sink) ?? AskNotebook(pages: document.pages.map { AskPageInfo(id: $0.id, size: $0.size, darkPaper: $0.paper.fill.luminance < 0.5) }, askedPage: 1),
      page: { id in document.pages.first { $0.id == id } }, storage: storage, assets: assets, previewer: previewer, flush: flush)
    return AskClient(transport: makeTransport(url), sink: sink, pageImages: provider)
  }

  private func sessionChanged(_ state: AskSessionState) {
    if state.stage == .closed { finishClosing() }
    wake()
    onChange?()
  }

  private func finishClosing() {
    builder.area = nil
    lastDrawing = nil
    mark.show(polygon: nil, darkPaper: true)
    setHint(nil)
  }

  // MARK: Frames

  /// First thing in a frame: the pen moves by the time since the last one.
  func frameStart() {
    guard !stack.entries.isEmpty else { return }
    ticks += 1
    stack.tick()
  }

  /// After a frame: the mark and the hint follow the camera.
  func frameTicked() {
    // The pen still has strokes to draw: the next frame is asked for now, after this one was drawn (a request made while it was being drawn would be
    // spent on it and the frame loop would go to sleep).
    if stack.isBusy { wake() }
    refreshMark()
    refreshHint()
  }

  /// A page the drawing is on, and that page's box in the notebook.
  private func revealed(_ boxes: [(page: PageID, box: Rect)]) {
    guard let last = boxes.last else { return }
    lastDrawing = (last.page, boxes.filter { $0.page == last.page }.reduce(last.box) { $0.union($1.box) })
    refreshHint()
  }

  private func refreshMark() {
    guard let area = builder.area else { return }
    let now = camera(), layoutNow = layout()
    if markedCamera == now, markedLayout == layoutNow { return }
    markedCamera = now
    markedLayout = layoutNow
    guard let frame = layoutNow.frames.first(where: { $0.id == area.page }) else {
      mark.show(polygon: nil, darkPaper: true)
      return
    }
    let dark = document.pages.first { $0.id == area.page }.map { $0.paper.fill.luminance < 0.5 } ?? true
    mark.show(polygon: AreaMark.viewPolygon(outline: area.outline, pageOrigin: frame.rect.origin, camera: now).map { CGPoint(x: $0.x, y: $0.y) }, darkPaper: dark)
  }

  private func refreshHint() {
    guard let drawing = lastDrawing, isOpen else {
      setHint(nil)
      return
    }
    let layoutNow = layout()
    guard let frame = layoutNow.frames.first(where: { $0.id == drawing.page }) else {
      setHint(nil)
      return
    }
    let box = Rect(origin: drawing.box.origin + frame.rect.origin, size: drawing.box.size)
    setHint(OffViewHint.evaluate(drawing: box, pageNumber: frame.index + 1, camera: camera()))
  }

  private func setHint(_ new: OffViewHint?) {
    guard new != hint else { return }
    hint = new
    observers.notify { $0.askController(self, didChangeHint: new) }
  }

  /// The hint was tapped: the view glides to the drawing (only ever by his tap).
  public func goToHint() {
    guard let hint else { return }
    onGoTo?(hint)
  }
  var onGoTo: ((OffViewHint) -> Void)?
  /// The session moved on (the screen's readout follows).
  var onChange: (() -> Void)?

  // MARK: Tests and the readout

  /// "ask=<stage>:<drafts>" for the UI tests' readout.
  var readout: String {
    let stage: String
    switch session.state.stage {
    case .closed: stage = "closed"
    case .composing: stage = "composing"
    case .working: stage = "working"
    case .queued: stage = "queued"
    case .drawing: stage = "drawing"
    case .answered: stage = "answered"
    case .failed: stage = "failed"
    }
    let strokes = stack.entries.reduce(0) { $0 + $1.draft.ops.reduce(0) { $0 + $1.strokes.count } }
    let shown = stack.store.totalStrokeCount
    let pending = stack.entries.reduce(0) { $0 + $1.playback.pendingStrokeCount }
    return "ask=\(stage) askStrokes=\(strokes) askShown=\(shown) askPending=\(pending) askTicks=\(ticks)"
  }

  /// Everything the playback has left is shown at once.
  public func finishDrawingNow() { stack.finishNow(); wake() }
}
private extension RGBA {
  /// Rec. 709 luma of the colour (0 black ... 1 white).
  var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}
#endif
