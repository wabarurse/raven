import SwiftUI
import UIKit

/// The one object a notebook screen talks to for ink: it owns a
/// `TwozeroHnoteGroundView`, turns its Expo-style events into closures and its
/// promise-style functions into async calls. It began as the Capacitor
/// `HnoteCanvasPlugin` minus the bridge; since 2026-11-08 ravenh's canvas is
/// its own (approved divergence) — the stroke/page model lives in
/// `Canvas/Model` (`Pen`/`PenFactory`, `PageBackground`/`PageGrid`,
/// `CanvasPalette`, `NotebookLoadProgress`) and is not kept in step with
/// `mobile/raven`'s copy.
@MainActor
final class HnoteCanvasController: ObservableObject {
  let ground: TwozeroHnoteGroundView

  // MARK: - Load gate

  /// The ground view's report on the page under the viewport (the only page
  /// of an infinite note): "loading" while its PKDrawing, background or any
  /// image layer is still being read/decoded or the page has no bounds yet,
  /// "ready" once all of it is applied and laid out, "failed" when a blob could
  /// not be read and nothing else is in flight (the next `setPages` retries).
  @Published private(set) var loadState = "loading"
  /// Latched true on the first "ready" (or by `showDespiteFailedLoad`): the
  /// notebook screen shows the canvas only once this is true, and never hides
  /// it again — a later media edit must not bring the placeholder back.
  @Published private(set) var isReady = false
  /// True when `isReady` was opened by the `readyTimeout` safety net rather than a "ready" report.
  private(set) var timedOut = false
  /// Pages settled (ready or failed) / pages in the notebook — the placeholder's progress bar.
  @Published private(set) var pagesReady = 0
  @Published private(set) var pagesTotal = 0
  var progress: Double { pagesTotal == 0 ? 0 : Double(pagesReady) / Double(pagesTotal) }
  private let readyTimeout: TimeInterval
  /// A second line under "loading…" (the sync status while a blob is still
  /// downloading on a first launch); the notebook model sets it.
  @Published var loadingDetail: String?
  var onLoadStateChanged: ((_ state: String) -> Void)?
  var onReady: ((_ elapsedMs: Int) -> Void)?

  var onDrawingChanged: ((_ pageId: String) -> Void)?
  var onHistoryChanged: ((_ pageId: String, _ canUndo: Bool, _ canRedo: Bool) -> Void)?
  var onImagesRestored: ((_ pageId: String, _ images: [HnoteImageRecord]) -> Void)?
  var onActivePageChange: ((_ index: Int, _ pageId: String) -> Void)?
  var onRequestCreatePage: (() -> Void)?
  var onRequestPenTool: (() -> Void)?
  /// An Apple Pencil double-tap (or Pencil Pro squeeze) with the system's
  /// preferred action for it (`UIPencilInteraction.preferredTapAction` /
  /// `preferredSqueezeAction`).
  var onPencilShortcut: ((UIPencilPreferredAction) -> Void)?
  private let pencilShortcuts = PencilShortcutHandler()
  var onPageLongPress: ((_ pageId: String) -> Void)?
  var onImageTransformChanged: ((_ pageId: String, _ imageId: String, _ geometry: ImageGeometry) -> Void)?
  var onSelectionScreenshot: ((_ path: String) -> Void)?
  var onImageDeleteRequested: ((_ pageId: String, _ imageId: String) -> Void)?
  var onPasteImage: ((_ pageId: String, _ path: String, _ aspectRatio: Double, _ x: Double, _ y: Double) -> Void)?

  private var pageIds: [String] = []

  private var gateTimeout: Task<Void, Never>?

  /// `readyTimeout`: the safety net — whatever the ground view reports (or
  /// fails to), the canvas is revealed and a warning logged after this long,
  /// so a bug can never leave "loading…" up forever.
  init(layout: HnoteLayout, readyTimeout: TimeInterval = CanvasConstants.loadGateTimeout) {
    ground = TwozeroHnoteGroundView()
    ground.minZoom = CanvasConstants.minZoom
    ground.maxZoom = CanvasConstants.maxZoom
    ground.pageAspectRatio = CanvasConstants.pageAspectRatio
    ground.pageMargin = CanvasConstants.pageMargin
    ground.pageGap = CanvasConstants.pageGap
    ground.layout = layout.rawValue
    self.readyTimeout = readyTimeout
    wire()
    armGateTimeout()
    pencilShortcuts.onAction = { [weak self] action in self?.onPencilShortcut?(action) }
    ground.addInteraction(pencilShortcuts.makeInteraction())
  }

  /// The safety net restarts whenever loading makes progress: a big notebook
  /// that keeps decoding pages is waited for; one that stalls is shown after
  /// `readyTimeout` without a new page settling.
  private func armGateTimeout() {
    gateTimeout?.cancel()
    gateTimeout = Task { [weak self, readyTimeout] in
      try? await Task.sleep(nanoseconds: UInt64(max(0, readyTimeout) * 1_000_000_000))
      guard !Task.isCancelled, let self, !self.isReady else { return }
      NSLog("[ravenh] notebook not ready after %.0f ms without progress (%@, %d/%d pages); showing it anyway",
            readyTimeout * 1000, self.loadState, self.pagesReady, self.pagesTotal)
      self.isReady = true
      self.timedOut = true
    }
  }

  private func wire() {
    ground.onDrawingChanged.handler = { [weak self] p in self?.onDrawingChanged?(p["pageId"] as? String ?? "") }
    ground.onHistoryChanged.handler = { [weak self] p in
      self?.onHistoryChanged?(p["pageId"] as? String ?? "", p["canUndo"] as? Bool ?? false, p["canRedo"] as? Bool ?? false)
    }
    ground.onImagesRestored.handler = { [weak self] p in
      let images = (p["images"] as? [[String: Any]] ?? []).map(HnoteImageRecord.init(json:))
      self?.onImagesRestored?(p["pageId"] as? String ?? "", images)
    }
    ground.onActivePageChange.handler = { [weak self] p in
      self?.onActivePageChange?(p["index"] as? Int ?? 0, p["pageId"] as? String ?? "")
    }
    ground.onRequestCreatePage.handler = { [weak self] _ in self?.onRequestCreatePage?() }
    ground.onRequestPenTool.handler = { [weak self] _ in self?.onRequestPenTool?() }
    ground.onPageLongPress.handler = { [weak self] p in self?.onPageLongPress?(p["pageId"] as? String ?? "") }
    ground.onImageTransformChanged.handler = { [weak self] p in
      let n = { (key: String) in (p[key] as? NSNumber)?.doubleValue ?? 0 }
      self?.onImageTransformChanged?(
        p["pageId"] as? String ?? "", p["imageId"] as? String ?? "",
        ImageGeometry(x: n("x"), y: n("y"), width: n("width"), height: n("height"), rotation: n("rotation")))
    }
    ground.onSelectionScreenshot.handler = { [weak self] p in self?.onSelectionScreenshot?(p["path"] as? String ?? "") }
    ground.onImageDeleteRequested.handler = { [weak self] p in
      self?.onImageDeleteRequested?(p["pageId"] as? String ?? "", p["imageId"] as? String ?? "")
    }
    ground.onPasteImage.handler = { [weak self] p in
      let n = { (key: String) in (p[key] as? NSNumber)?.doubleValue ?? 0 }
      self?.onPasteImage?(p["pageId"] as? String ?? "", p["path"] as? String ?? "", n("aspectRatio"), n("x"), n("y"))
    }
    ground.onReadyChanged.handler = { [weak self] p in
      guard let self else { return }
      let state = p["state"] as? String ?? "loading"
      self.loadState = state
      let settled = p["pagesReady"] as? Int ?? 0
      self.pagesTotal = p["pagesTotal"] as? Int ?? 0
      if settled > self.pagesReady, !self.isReady { self.armGateTimeout() }
      self.pagesReady = settled
      if state == "ready", !self.isReady {
        self.isReady = true
        self.gateTimeout?.cancel()
        self.onReady?(p["elapsedMs"] as? Int ?? 0)
      }
      self.onLoadStateChanged?(state)
    }
  }

  /// Opens the gate on a "failed" page: nothing is syncing, so the missing
  /// blob is not about to arrive and the page is shown as it is (the canvas
  /// keeps retrying on the next pages push, as before).
  func showDespiteFailedLoad() {
    guard !isReady, loadState == "failed" else { return }
    isReady = true
  }

  // MARK: - Props

  /// Push the current page list (ids, drawing/background URLs, template,
  /// image layers). The ground view diffs by id and re-syncs the rest.
  func setPages(_ pages: [HnotePage]) {
    pageIds = pages.map(\.id)
    ground.setPages(pages.map { page in
      HnotePageRecord(json: [
        "id": page.id,
        "drawingUrl": page.drawingUrl ?? "",
        "backgroundUrl": page.backgroundUrl ?? "",
        "template": page.template,
        "images": page.images.map { ["id": $0.id, "url": $0.url, "x": $0.x, "y": $0.y, "width": $0.width, "height": $0.height, "rotation": $0.rotation] },
      ])
    })
  }

  func setTool(_ tool: CanvasTool) { ground.setTool(tool.canvasName) }
  func setEraser(_ config: EraserConfig) { ground.setEraser(config) }
  func setScribbleToErase(_ on: Bool) { ground.setScribbleToErase(on) }
  func setColor(_ hex: String) { ground.setColor(hex) }
  func setStrokeWidth(_ width: Double) { ground.setStrokeWidth(width) }
  func setNib(_ nib: PenNib) { ground.setNib(nib) }

  // MARK: - Page-keyed async functions

  private func call(_ body: (Promise) -> Void) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      body(Promise(
        resolve: { _ in continuation.resume() },
        reject: { code, message in continuation.resume(throwing: CanvasError(code: code, message: message)) }
      ))
    }
  }

  func exportDrawingToFile(pageId: String, url: URL) async throws {
    try await call { ground.exportDrawingToFile(pageId: pageId, path: url.absoluteString, promise: $0) }
  }

  func exportPreviewToFile(pageId: String, url: URL, scale: Double = 2) async throws {
    try await call { ground.exportPreviewToFile(pageId: pageId, scale: scale, path: url.absoluteString, promise: $0) }
  }

  func undo(pageId: String) async throws { try await call { ground.undo(pageId: pageId, promise: $0) } }
  func redo(pageId: String) async throws { try await call { ground.redo(pageId: pageId, promise: $0) } }

  func scrollToPage(index: Int, animated: Bool = true) async throws {
    try await call { ground.scrollToPage(index: index, animated: animated, promise: $0) }
  }

  /// Appends a pen stroke as if the user drew it — the UI smoke test's way to
  /// put ink on a page (the simulator has no Pencil).
  func drawStroke(pageId: String, points: [CGPoint]) async throws {
    try await call { ground.drawStroke(pageId: pageId, points: points, promise: $0) }
  }

  func currentContentSize() -> CGSize { ground.currentContentSize() }
  /// UI-test readout (`TwozeroHnoteGroundView.gestureReadout`).
  func gestureReadout() -> String { ground.gestureReadout() }
  /// UI-test hook (`TwozeroHnoteGroundView.holdTestStroke`).
  func holdTestStroke(seconds: TimeInterval) { ground.holdTestStroke(seconds: seconds) }

  // MARK: - Infinite canvas viewport

  /// Where an infinite canvas is looking right now (nil for a paged notebook or
  /// before the first layout) — what the notebook remembers for its next open.
  var viewport: CanvasViewport? {
    guard let current = ground.currentInfiniteViewport() else { return nil }
    return CanvasViewport(centerX: current.center.x, centerY: current.center.y, zoom: current.zoom)
  }

  /// Shows a remembered viewport. Safe before the view is on screen: the ground
  /// view applies it with its first layout instead of the origin.
  func restoreViewport(_ viewport: CanvasViewport) {
    ground.setInfiniteViewport(center: CGPoint(x: viewport.centerX, y: viewport.centerY), zoom: viewport.zoom)
  }

  /// Frames the drawing's bounding box (plus a margin). False when the canvas is
  /// still empty — nothing to jump to.
  @discardableResult
  func jumpToContent() -> Bool { ground.fitInfiniteContent(margin: CanvasConstants.jumpToContentMargin) }

  /// Whether the drawing's bounding box intersects what is on screen (nil for
  /// a paged notebook or an empty canvas) — how a test checks "jump to content" worked.
  var contentIsVisible: Bool? { ground.infiniteContentIsVisible() }

  /// Pans by screen points, as a finger would — the UI test's way to lose the content.
  func pan(dx: CGFloat, dy: CGFloat) async throws { try await call { ground.panBy(dx: dx, dy: dy, promise: $0) } }
}

struct CanvasError: Error, LocalizedError {
  let code: String
  let message: String
  var errorDescription: String? { message }
}

enum CanvasTool: String, CaseIterable, Identifiable {
  case pen, highlighter, eraser, lasso
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .pen: return "pencil.tip"
    case .highlighter: return "highlighter"
    case .eraser: return "eraser"
    case .lasso: return "lasso"
    }
  }
  /// What the canvas is told: the highlighter is PencilKit's pen tool with the
  /// marker nib (`PenNib.highlighter`), so the page keeps one inking path.
  var canvasName: String { self == .highlighter ? CanvasTool.pen.rawValue : rawValue }
  /// The tools that put ink down (what "previous tool" returns to).
  var inks: Bool { self == .pen || self == .highlighter }
}

/// Hosts the controller's ground view in SwiftUI, behind the load gate: until
/// the controller is `isReady` the note area shows raven's own placeholder
/// (the `.mobile-hnote` colour and the list's "loading…" wording, no spinner)
/// over the still-laying-out canvas, then swaps in one frame — the page never
/// appears empty with strokes and media popping in afterwards. The ground view
/// is created once per controller and simply re-attached on body updates; it
/// stays in the hierarchy underneath the placeholder so its pages get bounds
/// (PencilKit only renders a drawing into a laid-out canvas).
struct HnoteCanvasView: View {
  @ObservedObject var controller: HnoteCanvasController

  var body: some View {
    ZStack {
      GroundViewHost(controller: controller)
        .opacity(controller.isReady ? 1 : 0)
        .accessibilityHidden(!controller.isReady)
      if !controller.isReady {
        VStack(spacing: 10) {
          Text("loading…").font(Type.empty)
          // Every page loads before the notebook is shown; a bar says how far along.
          ProgressView(value: controller.progress)
            .progressViewStyle(.linear)
            .tint(Theme.muted)
            .frame(width: 160)
            .accessibilityIdentifier("hnote-loading-progress")
            .accessibilityValue("\(controller.pagesReady) of \(controller.pagesTotal) pages")
          if let detail = controller.loadingDetail { Text(detail).font(Type.sync) }
        }
        .foregroundStyle(Theme.muted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hnote-loading")
      }
    }
    .animation(nil, value: controller.isReady)
  }
}

private struct GroundViewHost: UIViewRepresentable {
  let controller: HnoteCanvasController

  func makeUIView(context: Context) -> TwozeroHnoteGroundView { controller.ground }
  func updateUIView(_ uiView: TwozeroHnoteGroundView, context: Context) {}
}

/// Receives Apple Pencil double-taps and (Pencil Pro) squeezes for the canvas.
/// Without it a double-tap did nothing in ravenh: the app never installed a
/// `UIPencilInteraction` (plan finding 5).
final class PencilShortcutHandler: NSObject, UIPencilInteractionDelegate {
  var onAction: ((UIPencilPreferredAction) -> Void)?

  func makeInteraction() -> UIPencilInteraction {
    let interaction = UIPencilInteraction()
    interaction.delegate = self
    return interaction
  }

  @available(iOS 17.5, *)
  func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
    onAction?(UIPencilInteraction.preferredTapAction)
  }

  @available(iOS 17.5, *)
  func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
    guard squeeze.phase == .ended else { return }
    onAction?(UIPencilInteraction.preferredSqueezeAction)
  }

  /// iOS 17.0–17.4 (the app's floor is 17.0).
  @available(iOS, introduced: 12.1, deprecated: 17.5)
  func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
    onAction?(UIPencilInteraction.preferredTapAction)
  }
}
