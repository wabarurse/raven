import Foundation

/// The notebook at runtime: the document, its layout and the movement controller, wired
/// together. It is the one object that knows all three, so none of them knows the others:
/// the document does not know about layout, the controller does not know about documents.
///
/// - the controller asks for a page (pull to add) -> the session adds it, re-lays-out, glides there;
/// - the document changes -> the session rebuilds the layout and tells the controller.
public final class NotebookSession: MovementControllerDelegate, DocumentObserver {
  public let document: Document
  public let movement: MovementController
  public private(set) var layout: NotebookLayout
  public let metrics: LayoutMetrics

  public init(document: Document, metrics: LayoutMetrics = .standard, viewport: Vec2 = .zero) {
    self.document = document
    self.metrics = metrics
    let initial = NotebookLayout(document: document, metrics: metrics)
    layout = initial
    movement = MovementController(layout: initial, viewport: viewport)
    movement.delegate = self
    document.observers.add(self)
  }

  public func movementControllerDidRequestNewPage(_ controller: MovementController) {
    document.addPage()
    if let frame = layout.frames.last {
      controller.glide(toCentre: controller.centreShowingTop(of: frame))
    }
  }

  public func document(_ document: Document, didChange change: DocumentChange) {
    layout = NotebookLayout(document: document, metrics: metrics)
    movement.setLayout(layout)
  }

  public func diagnostics(frame: FrameSnapshot) -> DiagnosticsSnapshot {
    DiagnosticsSnapshot(
      camera: movement.camera, limits: movement.limits, pageCount: document.pages.count,
      phase: movement.phase, pull: movement.pullProgress, frame: frame)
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
