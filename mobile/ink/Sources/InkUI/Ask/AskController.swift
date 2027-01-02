#if canImport(UIKit)
import UIKit
import InkAsk
import InkCore
import InkRender

/// What the question bar needs to know: which conversation it is asking in, and where that one is.
@MainActor
public protocol AskControllerObserver: AnyObject {
  /// The bar's state changed (a new card, another card picked, an answer coming in); stage `.closed` means the bar is away.
  func askController(_ controller: AskController, didChangeBar state: AskSessionState)
}

/// "Ask" on one open notebook: the cards (each one's lassoed area, its conversation with orca and its drawing), the one bar that asks in the card picked last, and the
/// mark on the page.
/// The notebook screen owns one; the app's question bar (SwiftUI) drives it, the screen gives it the frames.
///
/// - A card is its own little notebook (`AskNotebook`, one page 360 units wide, as tall as its answer) drawn by its own renderer, floating over the page in page units.
///   Nothing is ever drawn on the page, saved or synced; the cards live as long as the notebook is open (saving them is the next change: `AskCardRecord` is what it would keep).
/// - Deleting a card is one step of the undo stack and closes a running ask; leaving the notebook closes every card.
///
/// Lifetime: this object holds everything the client and the playback only point at (the page snapshot, the sinks); it lives and dies with the notebook screen,
/// and `close()` (the screen going away) ends every ask and lets go.
@MainActor
public final class AskController: AskSessionObserver, StrokeStoreObserver {
  public let observers = ObserverList<AskControllerObserver>()
  /// The bar's state: the card it asks in, or `AskSessionState()` (stage `.closed`) while it is away.
  public private(set) var barState = AskSessionState()
  /// Counts up whenever the bar should take the keyboard (a card was made or picked).
  public private(set) var focusToken = 0
  /// Ask was picked and no address is set: the app opens Settings with a note.
  public var onNeedsAddress: (() -> Void)?
  /// Where orca listens; nil when no address is set.
  public var baseURL: () -> URL? = { nil }
  /// The open notebook's identity for the request.
  public var notebook: () -> (id: String, title: String) = { (id: "", title: "Notebook") }
  /// The network of an ask (the URLSession one; a test may hand its own).
  public var makeTransport: (URL) -> AskTransport = { URLSessionAskTransport(baseURL: $0) }
  /// The session moved on, or a card did (the screen's readout follows).
  var onChange: (() -> Void)?

  /// The scale a new card is shown at (`AskCardMetrics.defaultScale`; a launch flag tries others).
  private let defaultScale: Double
  private let document: InkCore.Document
  private let selection: SelectionController
  private let commands: CommandStack
  private let pen: PenConfigurationStore
  private let layout: () -> NotebookLayout
  private let camera: () -> Camera
  private let picture: (PageID, Rect, Double) -> NotebookRenderer.PendingImage?
  private let metal: () -> MetalContext?
  /// The cards' own frame clock: runs while a pen is drawing or a card's picture is stale, sleeps otherwise (the page's frame loop is not woken for a card).
  private let clock = AskFrameClock()
  private let mark = AskAreaMarkView()
  private let connectors = AskConnectorsView()
  private let layer = AskCardsLayerView()
  private var cards: [AskCard] = []
  private var views: [UUID: AskCardView] = [:]
  private var active: AskCard?
  private var dirty: Set<UUID> = []
  private var drawnSizes: [UUID: CGSize] = [:]
  private var ticks = 0
  private var placedCamera: Camera?
  private var placedLayout: NotebookLayout?
  private var dragStarts: [UUID: Vec2] = [:]

  init(context: InkNotebookContext, selection: SelectionController, pen: PenConfigurationStore, layout: @escaping () -> NotebookLayout, camera: @escaping () -> Camera,
       picture: @escaping (PageID, Rect, Double) -> NotebookRenderer.PendingImage?, metal: @escaping () -> MetalContext?) {
    document = context.document
    defaultScale = context.options.askScale ?? AskCardMetrics.defaultScale
    commands = context.commands
    self.selection = selection
    self.pen = pen
    self.layout = layout
    self.camera = camera
    self.picture = picture
    self.metal = metal
    clock.onFrame = { [weak self] in self?.cardFrame() }
  }

  /// The mark, the lines and the cards go into the screen's view (in that order, over the page and under the screen's own chrome).
  func install(in container: UIView) {
    for view in [mark, connectors, layer] as [UIView] {
      view.frame = container.bounds
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      container.addSubview(view)
    }
  }

  /// A touch on this view is a card's: the screen's recognizers of the page must not take it (a Pencil stroke on a card writes nothing on the page below).
  func owns(_ view: UIView) -> Bool { view !== layer && view.isDescendant(of: layer) }

  // MARK: Cards

  public var cardCount: Int { cards.count }
  public var isOpen: Bool { barState.stage != .closed }

  /// "Ask" was picked in the lasso's menu: a card opens beside the lassoed area (the lasso lets go of it: it is his to draw on again) and the bar opens on it; with no
  /// address set the app is asked to open Settings instead.
  public func beginFromSelection() {
    guard baseURL() != nil else {
      onNeedsAddress?()
      return
    }
    guard let current = selection.selection, let page = document.pages.first(where: { $0.id == current.page }) else { return }
    selection.clear()
    open(on: page, anchor: current.area, outline: current.outline)
  }

  /// A card on an area of page 1, as if it had been lassoed (a launch flag for UI tests and screenshots).
  func beginOnFirstPage(area rect: Rect) {
    guard baseURL() != nil, let page = document.pages.first else { return }
    open(on: page, anchor: rect, outline: [Vec2(rect.minX, rect.minY), Vec2(rect.maxX, rect.minY), Vec2(rect.maxX, rect.maxY), Vec2(rect.minX, rect.maxY)])
  }

  private func open(on page: Page, anchor: Rect, outline: [Vec2]) {
    let others = cards.filter { $0.record.page == page.id }.map(\.frame)
    let placed = AskCardPlacer.place(anchor: anchor, page: page.size, size: AskCardMetrics.size(height: AskCardMetrics.minimumHeight, scale: defaultScale), others: others)
    let record = AskCardRecord(page: page.id, anchor: anchor, origin: placed.origin, scale: defaultScale)
    let card = makeCard(record, paper: page.paper.fill, outline: outline)
    card.session.open()
    add(card)
    activate(card)
  }

  private func makeCard(_ record: AskCardRecord, paper: RGBA, outline: [Vec2]) -> AskCard {
    let dark = paper.luminance < 0.5
    let page = AskPageInfo(id: record.cardPage, size: Vec2(AskCardMetrics.width, AskCardMetrics.maximumHeight), darkPaper: dark)
    let pen = pen
    let drafts = AskCardDrafts(notebook: AskNotebook(page: page), style: { InkStyle(penWidth: min(max(pen.configuration.thickness, 1.5), 4)) })
    weak var weakSelf: AskController?
    let builder = AskRequestBuilder(
      area: .init(page: record.page, outline: outline, box: record.anchor), pages: { weakSelf?.pageInfos() ?? [] }, pen: pen,
      notebook: { weakSelf?.notebook() ?? (id: "", title: "Notebook") }, usedHeight: { drafts.usedHeight }, submitPicture: picture)
    let session = AskSession(requests: builder, drafts: drafts) { sink in weakSelf?.makeClient(sink: sink) }
    weakSelf = self
    let card = AskCard(record: record, paper: paper, outline: outline, session: session, drafts: drafts, builder: builder)
    session.observers.add(self)
    drafts.store.observers.add(self)
    drafts.onChange = { [weak self, weak card] in
      guard let self, let card else { return }
      card.grow(toInkBottom: card.drafts.shownBottom)
      self.contentChanged(card)
    }
    card.onChange = { [weak self, weak card] in
      guard let self, let card else { return }
      self.contentChanged(card)
    }
    return card
  }

  private func add(_ card: AskCard) {
    cards.append(card)
    let view = AskCardView(cardID: card.id)
    view.onDelete = { [weak self, weak card] in if let self, let card { self.delete(card) } }
    view.onToggle = { [weak self, weak card] in if let self, let card { self.toggleCollapsed(card) } }
    view.onTap = { [weak self, weak card] in if let self, let card { self.activate(card) } }
    view.onDrag = { [weak self, weak card] translation, state in if let self, let card { self.dragged(card, by: translation, state: state) } }
    view.onResize = { [weak self, weak card] width, state in if let self, let card { self.resized(card, toWidth: width, state: state) } }
    view.onAdjust = { [weak self, weak card] step in if let self, let card { self.setScale(card, card.record.scale + 0.1 * Double(step)) } }
    views[card.id] = view
    layer.addSubview(view)
    dirty.insert(card.id)
    placedCamera = nil
    refreshSoon()
  }

  private func pageInfos() -> [AskPageInfo] {
    document.pages.map { AskPageInfo(id: $0.id, size: $0.size, darkPaper: $0.paper.fill.luminance < 0.5) }
  }

  private func makeClient(sink: AskDrawSink) -> AskClient? {
    guard let url = baseURL() else { return nil }
    return AskClient(transport: makeTransport(url), sink: sink)
  }

  // MARK: The bar

  /// The bar's field and buttons: they act on the card it is open on.
  public func setQuestion(_ text: String) { active?.session.setQuestion(text) }
  public func send() { active?.session.send() }

  /// The bar goes. The card stays (it keeps drawing, and a tap on it brings the bar back), unless nothing was ever asked on it: then it goes too, silently.
  public func closeBar() {
    guard let card = active else { return }
    active = nil
    if card.session.transcript.isEmpty, !card.isRunning, card.session.state.question.isEmpty { discard(card) }
    publishBar()
    refreshMark()
  }

  private func activate(_ card: AskCard) {
    active = card
    focusToken += 1
    placedCamera = nil
    publishBar()
    refreshSoon()
  }

  private func publishBar() {
    let state = active?.session.state ?? AskSessionState()
    guard state != barState else { return }
    barState = state
    observers.notify { $0.askController(self, didChangeBar: state) }
    onChange?()
  }

  public func askSession(_ session: AskSession, didChange state: AskSessionState) {
    guard let card = cards.first(where: { $0.session === session }) else { return }
    if card === active { publishBar() }
    contentChanged(card)
  }

  // MARK: Deleting, collapsing, moving

  /// The card's delete button, or the collapsed circle's menu: it goes at once, with no question, a running ask's connection is closed, and one undo brings it back.
  func delete(_ card: AskCard) {
    let snapshot = AskCardSnapshot(record: card.snapshot, paper: card.paper, outline: card.outline)
    commands.perform(AskCardDeletion(card: snapshot, controller: self))
  }

  /// A deletion's effect (performed and redone): the card's ask is closed, its ink cleared, its views gone.
  func remove(cardID: UUID) {
    guard let card = cards.first(where: { $0.id == cardID }) else { return }
    discard(card)
    publishBar()
    refreshMark()
    onChange?()
  }

  private func discard(_ card: AskCard) {
    card.session.close()
    card.session.observers.remove(self)
    card.drafts.store.observers.remove(self)
    cards.removeAll { $0 === card }
    if active === card { active = nil }
    views.removeValue(forKey: card.id)?.removeFromSuperview()
    connectors.remove(card.id)
    dirty.remove(card.id)
    drawnSizes.removeValue(forKey: card.id)
    dragStarts.removeValue(forKey: card.id)
    requestFrame()
  }

  /// A deletion's undo: the card is back where it was, its answers drawn again, and a follow-up may be asked.
  func restore(_ snapshot: AskCardSnapshot) {
    guard !cards.contains(where: { $0.id == snapshot.record.id }) else { return }
    let card = makeCard(snapshot.record, paper: snapshot.paper, outline: snapshot.outline)
    var said: String?
    for answer in snapshot.record.answers { said = AskAnswerReplay.apply(answer, to: card.drafts.beginDraft()) ?? said }
    card.drafts.showAtOnce()
    card.session.restore(turns: snapshot.record.turns, textLine: said)
    card.grow(toInkBottom: card.drafts.shownBottom)
    add(card)
    onChange?()
  }

  func toggleCollapsed(_ card: AskCard) {
    card.record.collapsed.toggle()
    if !card.record.collapsed { dirty.insert(card.id) }
    if card.record.collapsed, active === card { closeBar() }
    placedCamera = nil
    UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) { self.layoutCards(force: true) }
    onChange?()
  }

  private func dragged(_ card: AskCard, by translation: CGPoint, state: UIGestureRecognizer.State) {
    let zoom = camera().zoom
    guard zoom > 0 else { return }
    switch state {
    case .began: dragStarts[card.id] = card.record.origin
    case .changed:
      guard let start = dragStarts[card.id] else { return }
      card.record.origin = start + Vec2(Double(translation.x), Double(translation.y)) / zoom
      layoutCards(force: true)
    default: dragStarts.removeValue(forKey: card.id)
    }
  }

  private func resized(_ card: AskCard, toWidth width: CGFloat, state: UIGestureRecognizer.State) {
    let zoom = camera().zoom
    guard zoom > 0, state == .changed || state == .ended else { return }
    setScale(card, Double(width) / (AskCardMetrics.width * zoom))
  }

  private func setScale(_ card: AskCard, _ scale: Double) {
    card.record.scale = min(max(scale, AskCardMetrics.scales.lowerBound), AskCardMetrics.scales.upperBound)
    dirty.insert(card.id)
    layoutCards(force: true)
  }

  // MARK: Leaving

  /// The notebook going away, or switching tabs: every ask is cancelled, every card and the mark go. Nothing of it was ever saved.
  public func close() {
    for card in cards { discard(card) }
    clock.stop()
    active = nil
    publishBar()
    refreshMark()
    onChange?()
  }

  // MARK: Frames

  private func requestFrame() { clock.run() }

  /// One frame of the cards' own clock: every pen moves by the time since the last frame, the cards are placed and drawn again where something changed; the
  /// clock sleeps when no pen is busy and nothing is stale.
  private func cardFrame() {
    ticks += 1
    for card in cards { card.drafts.tick() }
    layoutCards(force: false)
    refreshMark()
    if !cards.contains(where: { $0.drafts.isBusy }) { clock.sleep() }
  }

  /// After a frame of the page (its camera moved, its layout changed): the cards, their lines and the mark follow.
  func frameTicked() {
    layoutCards(force: false)
    refreshMark()
  }

  private func refreshSoon() {
    requestFrame()
    layoutCards(force: true)
    refreshMark()
  }

  private func contentChanged(_ card: AskCard) {
    dirty.insert(card.id)
    placedCamera = nil
    requestFrame()
    onChange?()
  }

  public func strokeStore(_ store: StrokeStore, page: PageID, didChange change: StrokeChange) {
    if case .loaded = change { return }
    guard let card = cards.first(where: { $0.drafts.store === store }) else { return }
    dirty.insert(card.id)
    requestFrame()
  }

  /// Puts every card where the camera and its page say, and draws the ones whose picture is stale. Cheap when nothing moved.
  private func layoutCards(force: Bool) {
    let now = camera(), layoutNow = layout()
    guard force || placedCamera != now || placedLayout != layoutNow || !dirty.isEmpty else { return }
    placedCamera = now
    placedLayout = layoutNow
    guard let container = layer.superview else { return }
    let visible = container.bounds.insetBy(dx: -80, dy: -80)
    let context = metal()
    for card in cards {
      guard let view = views[card.id] else { continue }
      guard let page = layoutNow.frames.first(where: { $0.id == card.record.page }) else {
        view.isHidden = true
        connectors.show(card.id, from: nil, to: nil, darkPaper: true)
        continue
      }
      let frame = card.frame
      let origin = now.viewPoint(fromNotebook: page.rect.origin + frame.origin)
      let drawing = CGRect(x: origin.x, y: origin.y, width: frame.width * now.zoom, height: frame.height * now.zoom)
      view.show(title: card.title, status: card.status, summary: card.spokenSummary, darkPaper: card.paper.luminance < 0.5)
      view.place(drawing: drawing, collapsed: card.record.collapsed)
      view.isHidden = !view.frame.intersects(visible)
      showConnector(card, page: page, camera: now, view: view)
      guard !view.isHidden, !card.record.collapsed, let context else { continue }
      let size = view.contentView.bounds.size
      if dirty.contains(card.id) || drawnSizes[card.id] != size {
        view.layoutIfNeeded()
        view.render(context: context, store: card.drafts.store, paper: card.paper, height: card.height)
        drawnSizes[card.id] = view.contentView.bounds.size
        dirty.remove(card.id)
      }
    }
    dirty = dirty.filter { id in views[id].map { $0.isHidden || $0.isCollapsed } ?? false }
  }

  private func showConnector(_ card: AskCard, page: PageFrame, camera now: Camera, view: AskCardView) {
    let anchor = card.record.anchor
    let top = now.viewPoint(fromNotebook: page.rect.origin + anchor.origin)
    let anchorView = Rect(x: top.x, y: top.y, width: anchor.width * now.zoom, height: anchor.height * now.zoom)
    let target = card.record.collapsed ? view.frame : view.frame.inset(by: UIEdgeInsets(top: AskCardView.headerHeight, left: 0, bottom: 0, right: 0))
    let ends = AskCardConnector.endpoints(anchor: anchorView, card: Rect(x: target.minX, y: target.minY, width: target.width, height: target.height))
    connectors.show(card.id, from: CGPoint(x: ends.dot.x, y: ends.dot.y), to: CGPoint(x: ends.end.x, y: ends.end.y), darkPaper: card.paper.luminance < 0.5)
  }

  /// The lassoed area of the card the bar is open on, marked on the page.
  private func refreshMark() {
    guard let card = active else {
      mark.show(polygon: nil, darkPaper: true)
      return
    }
    let now = camera(), layoutNow = layout()
    guard let frame = layoutNow.frames.first(where: { $0.id == card.record.page }) else {
      mark.show(polygon: nil, darkPaper: true)
      return
    }
    let polygon = AreaMark.viewPolygon(outline: card.outline, pageOrigin: frame.rect.origin, camera: now).map { CGPoint(x: $0.x, y: $0.y) }
    mark.show(polygon: polygon, darkPaper: card.paper.luminance < 0.5)
  }

  // MARK: Tests and the readout

  /// "ask=<stage> cards=<n> collapsed=<n> askStrokes=<n> askShown=<n> askPending=<n> askTicks=<n>" for the UI tests' readout.
  var readout: String {
    let stage: String
    switch barState.stage {
    case .closed: stage = "closed"
    case .composing: stage = "composing"
    case .working: stage = "working"
    case .drawing: stage = "drawing"
    case .answered: stage = "answered"
    case .failed: stage = "failed"
    }
    let counts = cards.map(\.drafts.counts)
    return "ask=\(stage) cards=\(cards.count) collapsed=\(cards.filter { $0.record.collapsed }.count) askStrokes=\(counts.reduce(0) { $0 + $1.accepted }) "
      + "askShown=\(counts.reduce(0) { $0 + $1.shown }) askPending=\(counts.reduce(0) { $0 + $1.pending }) askTicks=\(ticks)"
  }
}

/// A display link that runs only while asked to: the cards' frame clock.
@MainActor
final class AskFrameClock: NSObject {
  var onFrame: (() -> Void)?
  private var link: CADisplayLink?

  func run() {
    if let link {
      link.isPaused = false
      return
    }
    let made = CADisplayLink(target: self, selector: #selector(fire))
    made.add(to: .main, forMode: .common)
    link = made
  }

  func sleep() { link?.isPaused = true }

  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func fire() { onFrame?() }
}

extension RGBA {
  /// Rec. 709 luma of the colour (0 black ... 1 white).
  var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}
#endif
