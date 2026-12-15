import Foundation

/// The notebook at runtime: the document, its layout, the movement driver and pull-to-add, wired
/// together. It is the one object that knows all of them, so none of them knows the others:
/// the document does not know about layout, the driver does not know about documents.
///
/// - pull-to-add asks for a page -> the session adds it, re-lays-out, glides there;
/// - the document changes -> the session rebuilds the layout and tells the driver.
public final class NotebookSession: PullToAddDelegate, DocumentObserver {
  public let document: Document
  public let movement: MovementDriver
  public let pull: PullToAdd
  public private(set) var layout: NotebookLayout
  public let metrics: LayoutMetrics

  /// `makeDriver` builds the physics for a layout and viewport: `MovementController` by default,
  /// a scripted driver in tests, a `UIScrollView`-backed one if the owner's iPad prefers it.
  public init(
    document: Document, metrics: LayoutMetrics = .standard, viewport: Vec2 = .zero,
    makeDriver: (NotebookLayout, Vec2) -> MovementDriver = { MovementController(layout: $0, viewport: $1) }
  ) {
    self.document = document
    self.metrics = metrics
    let initial = NotebookLayout(document: document, metrics: metrics)
    layout = initial
    let driver = makeDriver(initial, viewport)
    movement = driver
    pull = PullToAdd(driver: driver)
    pull.delegate = self
    document.observers.add(self)
  }

  public func pullToAddDidRequestPage(_ pull: PullToAdd) {
    document.addPage()
    if let frame = layout.frames.last { movement.glide(toTopOf: frame) }
  }

  public func document(_ document: Document, didChange change: DocumentChange) {
    // A template switch changes what a page looks like, not where anything is.
    switch change {
    case .pageChanged, .newPageTemplateChanged: return
    default: break
    }
    layout = NotebookLayout(document: document, metrics: metrics)
    movement.setLayout(layout)
  }

  /// The page under the middle of the screen (the one a template switch applies to).
  public var currentPageIndex: Int { layout.nearestPageIndex(toY: movement.camera.centre.y) }

  /// The picker's action: `template` for the current page and for pages added from now on.
  public func setTemplate(_ template: PageTemplate) {
    document.setTemplate(template, forPageAt: currentPageIndex)
  }

  public func diagnostics(frame: FrameSnapshot, content: ContentStatistics = ContentStatistics(), pen: PenPathSnapshot = .empty, eraser: EraserSnapshot = .empty, selection: SelectionSnapshot = .empty) -> DiagnosticsSnapshot {
    let current = document.pages.indices.contains(currentPageIndex) ? document.pages[currentPageIndex].background.templateString : nil
    return DiagnosticsSnapshot(
      camera: movement.camera, limits: movement.limits, pageCount: document.pages.count,
      phase: movement.phase, pull: pull.progress, frame: frame, content: content, pen: pen, eraser: eraser, selection: selection,
      template: current ?? "custom", newPageTemplate: document.newPageTemplate.string)
  }
}

/// What the renderer needs to draw one frame, besides the camera: the pages and where they sit.
public struct NotebookScene {
  public let pages: [Page]
  public let layout: NotebookLayout

  public init(pages: [Page], layout: NotebookLayout) {
    self.pages = pages
    self.layout = layout
  }
}

extension NotebookSession {
  public var scene: NotebookScene { NotebookScene(pages: document.pages, layout: layout) }
}
