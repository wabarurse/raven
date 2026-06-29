import ExpoModulesCore
import PencilKit
import UIKit

/// A `UIPanGestureRecognizer` that only begins for Apple Pencil touches — used by
/// the eraser and lasso overlays so a finger drag (reserved for the Ground-level
/// pinch-zoom/pan camera over the whole document) never triggers either tool.
private class PencilOnlyPanGestureRecognizer: UIPanGestureRecognizer {
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard touches.allSatisfy({ $0.type == .pencil }) else {
      state = .failed
      return
    }
    super.touchesBegan(touches, with: event)
  }
}

/// A transparent view that claims finger touches but lets Apple Pencil touches
/// fall through to whatever's beneath it — the inverse pass-through trick from
/// `ImageLayerView.hitTest`, used by the page-level deselect overlay so tapping
/// blank canvas with a finger can deselect an image layer without ever
/// intercepting a pencil stroke.
private class FingerOnlyOverlayView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    if let touches = event?.allTouches, touches.contains(where: { $0.type == .pencil }) {
      return nil
    }
    return super.hitTest(point, with: event)
  }
}

/// One page's drawing surface — extracted from the original standalone
/// `TwozeroPencilkitView` so `TwozeroHnoteGroundView` can own a whole
/// multi-page document (stacking N of these inside a native `UIScrollView`)
/// instead of RN rendering one `PencilKitView` per page itself. The
/// pen/eraser/lasso/undo/redo/export/import logic below is unchanged from
/// `TwozeroPencilkitView` — this is an extraction, not a rewrite.
@available(iOS 14.0, *)
internal class HnotePageView: UIView, PKCanvasViewDelegate {
  let pageId: String

  private let backgroundImageView = UIImageView()
  private let canvasView = PKCanvasView()
  private let eraserOverlay = UIView()
  private let lassoOverlay = UIView()
  private let lassoShapeLayer = CAShapeLayer()
  private var lassoPoints: [CGPoint] = []
  private let deselectOverlay = FingerOnlyOverlayView()

  /// Indices (into `canvasView.drawing.strokes`) of the strokes currently
  /// captured by the lasso tool, or empty when nothing is selected.
  private var selectedStrokeIndices: Set<Int> = []
  private let selectionBoxView = UIView()
  private let selectionPreviewImageView = UIImageView()
  private var selectionDragStartCenter: CGPoint = .zero
  private var selectionDragBeforeDrawing: PKDrawing?

  private var currentTool: String = "pen"
  private var currentColor: UIColor = .black
  private var currentStrokeWidth: CGFloat = 4.0

  private var currentBackgroundUrl: String = ""
  private var backgroundLoadTask: URLSessionDataTask?
  private var imageLayerViews: [String: ImageLayerView] = [:]
  private var lastKnownBoundsSize: CGSize = .zero

  /// Fired on every stroke add/erase — `TwozeroHnoteGroundView` forwards this
  /// up to RN as `onDrawingChanged({ pageId })` to drive debounced auto-save.
  var onDrawingChanged: (() -> Void)?

  /// Fired when a finger drag/pinch/rotation on an image layer ends — forwarded
  /// up to RN as `onImageTransformChanged({ pageId, imageId, x, y, width, height,
  /// rotation })` to drive debounced auto-save of that layer's geometry.
  var onImageTransformChanged: ((String, Double, Double, Double, Double, Double) -> Void)?

  init(pageId: String) {
    self.pageId = pageId
    super.init(frame: .zero)
    backgroundColor = .white
    setupBackgroundImageView()
    setupCanvas()
    setupEraserOverlay()
    setupLassoOverlay()
    setupSelectionBox()
    setupDeselectOverlay()
    setupUndoGesture()
    applyTool()
  }

  required init?(coder: NSCoder) {
    fatalError("HnotePageView does not support storyboard/XIB instantiation")
  }

  /// GoodNotes-style shortcut: two fingers, two taps anywhere on the canvas undoes
  /// the last action, regardless of which tool is active.
  private func setupUndoGesture() {
    let undoTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoGesture))
    undoTap.numberOfTouchesRequired = 2
    undoTap.numberOfTapsRequired = 2
    addGestureRecognizer(undoTap)
  }

  @objc private func handleUndoGesture() {
    canvasView.undoManager?.undo()
  }

  /// The PDF-import backdrop, when present — sits behind the canvas and is
  /// never interactive (`isUserInteractionEnabled = false`), so it never
  /// intercepts pencil or finger touches.
  private func setupBackgroundImageView() {
    backgroundImageView.contentMode = .scaleAspectFit
    backgroundImageView.isUserInteractionEnabled = false
    backgroundImageView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(backgroundImageView)
    NSLayoutConstraint.activate([
      backgroundImageView.topAnchor.constraint(equalTo: topAnchor),
      backgroundImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
      backgroundImageView.trailingAnchor.constraint(equalTo: trailingAnchor),
      backgroundImageView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  private func setupCanvas() {
    // .pencilOnly (Apple's recommended default) means finger touches on the canvas
    // are ignored rather than drawing — isScrollEnabled=false and disabling the
    // canvas's own pinch recognizer mean a finger touch isn't claimed by this view
    // at all, so it bubbles up to the Ground-level scroll view that owns
    // zooming/panning the whole document.
    canvasView.drawingPolicy = .pencilOnly
    canvasView.isScrollEnabled = false
    canvasView.pinchGestureRecognizer?.isEnabled = false
    // .clear, not .white: an opaque canvas would paint over `backgroundImageView`
    // (PDF-import backdrop), which sits behind it. This view's own
    // `backgroundColor = .white` (set in `init`) already provides the white
    // page backdrop for pages with no background image.
    canvasView.backgroundColor = .clear
    canvasView.isOpaque = false
    // PencilKit dynamically re-renders near-black/near-white ink between light
    // and dark appearance (it assumes you're drawing on an adaptive system
    // background) — black strokes turn mostly-white-on-black and vanish
    // against this view's always-white page backdrop when the iPad is in
    // Dark Mode. Pinning to `.light` disables that adaptation since our page
    // background never actually changes with system appearance.
    canvasView.overrideUserInterfaceStyle = .light
    canvasView.delegate = self
    canvasView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(canvasView)

    NSLayoutConstraint.activate([
      canvasView.topAnchor.constraint(equalTo: topAnchor),
      canvasView.leadingAnchor.constraint(equalTo: leadingAnchor),
      canvasView.trailingAnchor.constraint(equalTo: trailingAnchor),
      canvasView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  private func setupEraserOverlay() {
    eraserOverlay.backgroundColor = .clear
    eraserOverlay.translatesAutoresizingMaskIntoConstraints = false
    eraserOverlay.isHidden = true
    addSubview(eraserOverlay)

    NSLayoutConstraint.activate([
      eraserOverlay.topAnchor.constraint(equalTo: topAnchor),
      eraserOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
      eraserOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
      eraserOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    let pan = PencilOnlyPanGestureRecognizer(target: self, action: #selector(handleEraserPan(_:)))
    pan.maximumNumberOfTouches = 1
    eraserOverlay.addGestureRecognizer(pan)
  }

  /// `PKLassoTool` has no public API to read back what it selected — Apple never
  /// exposed selection introspection — so a "screenshot the captured area" feature
  /// needs its own gesture-driven lasso instead of the native tool.
  private func setupLassoOverlay() {
    lassoOverlay.backgroundColor = .clear
    lassoOverlay.translatesAutoresizingMaskIntoConstraints = false
    lassoOverlay.isHidden = true
    addSubview(lassoOverlay)

    NSLayoutConstraint.activate([
      lassoOverlay.topAnchor.constraint(equalTo: topAnchor),
      lassoOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
      lassoOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
      lassoOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    lassoShapeLayer.strokeColor = UIColor.systemBlue.cgColor
    lassoShapeLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.15).cgColor
    lassoShapeLayer.lineWidth = 1.5
    lassoShapeLayer.lineDashPattern = [4, 3]
    lassoOverlay.layer.addSublayer(lassoShapeLayer)

    let pan = PencilOnlyPanGestureRecognizer(target: self, action: #selector(handleLassoPan(_:)))
    pan.maximumNumberOfTouches = 1
    lassoOverlay.addGestureRecognizer(pan)
  }

  /// The persistent selection box shown once a lasso loop completes — replaces
  /// the dashed in-progress lasso path. Drag to move the selected strokes as a
  /// group; tap to bring up the Copy/Delete/Deselect menu.
  private func setupSelectionBox() {
    selectionBoxView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.12)
    selectionBoxView.layer.borderColor = UIColor.systemBlue.cgColor
    selectionBoxView.layer.borderWidth = 1.5
    selectionBoxView.isHidden = true
    addSubview(selectionBoxView)

    // Shows a rasterized copy of just the selected strokes while dragging, so
    // the ink visibly moves with the box instead of staying put until release.
    selectionPreviewImageView.contentMode = .scaleToFill
    selectionPreviewImageView.isUserInteractionEnabled = false
    selectionPreviewImageView.isHidden = true
    selectionBoxView.addSubview(selectionPreviewImageView)

    let pan = PencilOnlyPanGestureRecognizer(target: self, action: #selector(handleSelectionBoxPan(_:)))
    selectionBoxView.addGestureRecognizer(pan)
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleSelectionBoxTap))
    tap.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
    selectionBoxView.addGestureRecognizer(tap)
  }

  /// Claims finger taps on blank canvas to deselect the active image layer
  /// (if any) — Apple Pencil touches pass straight through to whatever's
  /// beneath, via `FingerOnlyOverlayView`'s `hitTest` override.
  private func setupDeselectOverlay() {
    deselectOverlay.backgroundColor = .clear
    addSubview(deselectOverlay)
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleDeselectTap))
    deselectOverlay.addGestureRecognizer(tap)
  }

  @objc private func handleDeselectTap() {
    deselectAllImages()
  }

  private func deselectAllImages() {
    for layerView in imageLayerViews.values { layerView.setSelected(false) }
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    eraserOverlay.frame = bounds
    lassoOverlay.frame = bounds
    deselectOverlay.frame = bounds

    // Image geometry is normalized to this view's bounds, so a bounds-size
    // change (e.g. device rotation) needs every non-interacting layer
    // re-positioned — `setImages` only re-runs when RN's `images` prop changes.
    if bounds.size != lastKnownBoundsSize {
      lastKnownBoundsSize = bounds.size
      for layerView in imageLayerViews.values {
        layerView.reapplyForBoundsChange(pageBounds: bounds)
      }
    }
  }

  // Route pencil touches directly to the correct target, bypassing the image
  // layer z-order entirely. hitTest returning nil from ImageLayerView should
  // already do this, but nil-event hitTest calls (e.g. from UIKit internals)
  // skip the pencil guard and can let image-layer gesture recognizers claim
  // the touch first. An explicit override here is the guaranteed fix.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    if let touches = event?.allTouches, touches.contains(where: { $0.type == .pencil }) {
      switch currentTool {
      case "eraser": return eraserOverlay
      case "lasso":  return lassoOverlay
      default:       return canvasView
      }
    }
    return super.hitTest(point, with: event)
  }

  // MARK: - Tool application

  /// Whole-stroke eraser is intentionally NOT PKEraserTool: Apple's eraser only
  /// trims/masks the part of a stroke under the touch, but GoodNotes-style erasing
  /// removes the entire stroke on contact. We achieve that by disabling PKCanvasView's
  /// own drawing while "eraser" is active and hit-testing strokes ourselves instead.
  private func applyTool() {
    switch currentTool {
    case "eraser":
      canvasView.isUserInteractionEnabled = false
      eraserOverlay.isHidden = false
      lassoOverlay.isHidden = true
    case "lasso":
      canvasView.isUserInteractionEnabled = false
      eraserOverlay.isHidden = true
      lassoOverlay.isHidden = false
    default: // "pen"
      canvasView.isUserInteractionEnabled = true
      eraserOverlay.isHidden = true
      lassoOverlay.isHidden = true
      // `.fountainPen` (iOS 17+) gives the pressure-sensitive, tapered stroke
      // GoodNotes' fountain pen has — `.pen` is a flat, uniform-width line.
      // Falls back to `.pen` pre-iOS 17, where `.fountainPen` doesn't exist.
      let inkType: PKInkingTool.InkType
      if #available(iOS 17.0, *) {
        inkType = .fountainPen
      } else {
        inkType = .pen
      }
      canvasView.tool = PKInkingTool(inkType, color: currentColor, width: currentStrokeWidth)
    }
  }

  // MARK: - Background image

  /// `""` is the "no background" sentinel — see `HnotePageRecord`.
  func setBackgroundUrl(_ urlString: String) {
    guard urlString != currentBackgroundUrl else { return }
    currentBackgroundUrl = urlString
    backgroundLoadTask?.cancel()
    backgroundLoadTask = nil

    guard !urlString.isEmpty, let url = URL(string: urlString) else {
      backgroundImageView.image = nil
      return
    }

    let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
      guard let self, error == nil, let data, let image = UIImage(data: data) else { return }
      DispatchQueue.main.async {
        // The page may have moved on to a different background by the time this
        // completes (fast scroll through a freshly-imported PDF) — only apply if
        // this load is still the one currently requested.
        guard self.currentBackgroundUrl == urlString else { return }
        self.backgroundImageView.image = image
      }
    }
    backgroundLoadTask = task
    task.resume()
  }

  // MARK: - Image layers

  /// Diffs the incoming image-layer records against the live `ImageLayerView`s,
  /// adding/removing as needed and pushing updated geometry to any layer that
  /// isn't currently mid-gesture (so we never fight the user's own drag).
  func setImages(_ images: [HnoteImageRecord]) {
    let incomingIds = Set(images.map(\.id))

    for (id, layerView) in imageLayerViews where !incomingIds.contains(id) {
      layerView.removeFromSuperview()
      imageLayerViews.removeValue(forKey: id)
    }

    for record in images {
      if let existing = imageLayerViews[record.id] {
        existing.apply(record, pageBounds: bounds)
      } else {
        let layerView = ImageLayerView(record: record)
        layerView.onTransformChanged = { [weak self] imageId, x, y, width, height, rotation in
          self?.onImageTransformChanged?(imageId, x, y, width, height, rotation)
        }
        layerView.onRequestSelect = { [weak self] in
          guard let self else { return }
          for (otherId, otherView) in self.imageLayerViews where otherId != record.id {
            otherView.setSelected(false)
          }
        }
        addSubview(layerView)
        layerView.apply(record, pageBounds: bounds)
        imageLayerViews[record.id] = layerView
      }
    }
  }

  // MARK: - Prop handlers

  func setTool(_ tool: String) {
    currentTool = tool
    applyTool()
    deselectAllImages()
    clearLassoSelection()
  }

  func setColor(_ hex: String) {
    currentColor = UIColor(hexString: hex) ?? .black
    applyTool()
  }

  func setStrokeWidth(_ width: Double) {
    currentStrokeWidth = CGFloat(width)
    applyTool()
  }

  // MARK: - Stroke eraser gesture

  @objc private func handleEraserPan(_ gesture: UIPanGestureRecognizer) {
    let point = gesture.location(in: canvasView)
    eraseStrokes(near: point)
  }

  /// Removes any stroke under `point` from the live drawing. Because we mutate
  /// `canvasView.drawing` directly, an erased stroke is gone from `.strokes` by the
  /// time the next pan-changed event fires, so a drag naturally erases each stroke
  /// it crosses exactly once without needing to track per-gesture state.
  ///
  /// Setting `.drawing` directly does NOT register with PKCanvasView's undoManager
  /// on its own, so each erase is registered manually — this is also what makes
  /// redo work, since the undo handler re-registers the inverse action.
  private func eraseStrokes(near point: CGPoint, radius: CGFloat = 18) {
    let before = canvasView.drawing
    var remaining: [PKStroke] = []
    var didErase = false

    for stroke in before.strokes {
      let expandedBounds = stroke.renderBounds.insetBy(dx: -radius, dy: -radius)
      guard expandedBounds.contains(point), strokeHit(stroke, near: point, radius: radius) else {
        remaining.append(stroke)
        continue
      }
      didErase = true
    }

    guard didErase else { return }
    let after = PKDrawing(strokes: remaining)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
  }

  private func registerDrawingUndo(from before: PKDrawing, to after: PKDrawing) {
    canvasView.undoManager?.registerUndo(withTarget: self) { target in
      target.canvasView.drawing = before
      target.registerDrawingUndo(from: after, to: before)
    }
  }

  /// Checks every recorded point on the stroke's path against `radius` of the touch
  /// point — `PKStrokePath` is a `RandomAccessCollection<PKStrokePoint>`, so this is a
  /// direct (if O(n)) distance-to-path hit test, which is plenty fast for the point
  /// counts a single drawing produces.
  private func strokeHit(_ stroke: PKStroke, near point: CGPoint, radius: CGFloat) -> Bool {
    let radiusSquared = radius * radius
    for strokePoint in stroke.path {
      let location = strokePoint.location
      let dx = location.x - point.x
      let dy = location.y - point.y
      if dx * dx + dy * dy <= radiusSquared {
        return true
      }
    }
    return false
  }

  // MARK: - Lasso selection gesture

  @objc private func handleLassoPan(_ gesture: UIPanGestureRecognizer) {
    let point = gesture.location(in: lassoOverlay)
    switch gesture.state {
    case .began:
      clearLassoSelection()
      lassoPoints = [point]
      updateLassoPath()
    case .changed:
      lassoPoints.append(point)
      updateLassoPath()
    case .ended:
      finishLassoLoop()
    default: // .cancelled, .failed
      lassoPoints = []
      updateLassoPath()
    }
  }

  private func updateLassoPath() {
    guard lassoPoints.count > 1 else {
      lassoShapeLayer.path = nil
      return
    }
    let path = UIBezierPath()
    path.move(to: lassoPoints[0])
    for point in lassoPoints.dropFirst() { path.addLine(to: point) }
    path.close()
    lassoShapeLayer.path = path.cgPath
  }

  /// Closes the just-drawn loop, selects every stroke any of whose points fall
  /// inside it (`lassoOverlay` and `canvasView` are plain siblings filling this
  /// view's bounds with no transform between them, so the polygon's coordinate
  /// space is also the drawing's), and swaps the dashed in-progress path for the
  /// persistent `selectionBoxView`.
  private func finishLassoLoop() {
    defer {
      lassoPoints = []
      updateLassoPath()
    }
    guard lassoPoints.count > 2 else { return }
    let path = UIBezierPath()
    path.move(to: lassoPoints[0])
    for point in lassoPoints.dropFirst() { path.addLine(to: point) }
    path.close()

    let strokes = canvasView.drawing.strokes
    var indices: Set<Int> = []
    for (index, stroke) in strokes.enumerated() {
      if stroke.path.contains(where: { path.contains($0.location) }) {
        indices.insert(index)
      }
    }
    guard !indices.isEmpty else { return }
    selectedStrokeIndices = indices
    showSelectionBox()
  }

  /// Clears any active selection (e.g. when switching tools) without altering
  /// the drawing itself.
  private func clearLassoSelection() {
    selectedStrokeIndices = []
    selectionBoxView.isHidden = true
  }

  private func selectionBoundingBox() -> CGRect? {
    guard !selectedStrokeIndices.isEmpty else { return nil }
    let strokes = canvasView.drawing.strokes
    var box: CGRect?
    for index in selectedStrokeIndices where strokes.indices.contains(index) {
      box = box?.union(strokes[index].renderBounds) ?? strokes[index].renderBounds
    }
    return box
  }

  private let selectionBoxPadding: CGFloat = 6

  private func showSelectionBox() {
    guard let box = selectionBoundingBox() else {
      selectionBoxView.isHidden = true
      return
    }
    selectionBoxView.frame = box.insetBy(dx: -selectionBoxPadding, dy: -selectionBoxPadding)
    selectionPreviewImageView.frame = CGRect(
      x: selectionBoxPadding, y: selectionBoxPadding, width: box.width, height: box.height
    )
    selectionBoxView.isHidden = false
  }

  @objc private func handleSelectionBoxPan(_ gesture: UIPanGestureRecognizer) {
    switch gesture.state {
    case .began:
      beginSelectionDrag()
    case .changed:
      let translation = gesture.translation(in: self)
      selectionBoxView.center = CGPoint(
        x: selectionDragStartCenter.x + translation.x, y: selectionDragStartCenter.y + translation.y
      )
    case .ended:
      let translation = gesture.translation(in: self)
      endSelectionDrag(translation: translation)
    default: // .cancelled, .failed
      endSelectionDrag(translation: .zero)
    }
  }

  /// Hides the selected strokes from the live `canvasView.drawing` (without
  /// registering an undo step — this is a transient visual swap) and shows a
  /// rasterized copy of just those strokes in `selectionPreviewImageView`
  /// instead, so dragging the box visibly drags the ink instead of leaving it
  /// in place until the gesture ends.
  private func beginSelectionDrag() {
    selectionDragStartCenter = selectionBoxView.center
    selectionDragBeforeDrawing = canvasView.drawing
    guard let box = selectionBoundingBox() else { return }

    let strokes = canvasView.drawing.strokes
    let selected = strokes.enumerated().filter { selectedStrokeIndices.contains($0.offset) }.map(\.element)
    let remaining = strokes.enumerated().filter { !selectedStrokeIndices.contains($0.offset) }.map(\.element)

    selectionPreviewImageView.image = PKDrawing(strokes: selected).image(from: box, scale: UIScreen.main.scale)
    selectionPreviewImageView.isHidden = false
    canvasView.drawing = PKDrawing(strokes: remaining)
  }

  /// Restores the original (pre-drag) drawing, then — for a real drag, not a
  /// cancelled one — rewrites each selected stroke's `transform` with the
  /// translation appended, so the move becomes a single undo-able step rather
  /// than the transient mid-gesture drawing swap from `beginSelectionDrag`.
  private func endSelectionDrag(translation: CGPoint) {
    guard let before = selectionDragBeforeDrawing else { return }
    canvasView.drawing = before
    selectionDragBeforeDrawing = nil
    selectionPreviewImageView.isHidden = true

    guard translation != .zero else {
      showSelectionBox()
      return
    }
    let delta = CGAffineTransform(translationX: translation.x, y: translation.y)
    var strokes = before.strokes
    for index in selectedStrokeIndices where strokes.indices.contains(index) {
      var stroke = strokes[index]
      stroke.transform = stroke.transform.concatenating(delta)
      strokes[index] = stroke
    }
    let after = PKDrawing(strokes: strokes)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
    showSelectionBox()
  }

  @objc private func handleSelectionBoxTap() {
    presentSelectionMenu()
  }

  private func presentSelectionMenu() {
    guard !selectedStrokeIndices.isEmpty else { return }
    var responder: UIResponder? = self
    while let current = responder, !(current is UIViewController) {
      responder = current.next
    }
    guard let viewController = responder as? UIViewController else { return }

    let alert = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
    alert.popoverPresentationController?.sourceView = selectionBoxView
    alert.popoverPresentationController?.sourceRect = selectionBoxView.bounds
    alert.addAction(UIAlertAction(title: "Copy", style: .default) { [weak self] _ in
      self?.copySelectionImage()
    })
    alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
      self?.deleteSelection()
    })
    alert.addAction(UIAlertAction(title: "Deselect", style: .cancel) { [weak self] _ in
      self?.clearLassoSelection()
    })
    viewController.present(alert, animated: true)
  }

  /// Rasterizes just the selected strokes' bounding box and places it on the
  /// system clipboard, pastable into any app via the standard iOS paste menu.
  private func copySelectionImage() {
    guard let box = selectionBoundingBox() else { return }
    let drawingRect = box.intersection(canvasView.bounds)
    guard !drawingRect.isEmpty else { return }
    let image = canvasView.drawing.image(from: drawingRect, scale: UIScreen.main.scale)
    UIPasteboard.general.image = image
  }

  private func deleteSelection() {
    let before = canvasView.drawing
    let remaining = before.strokes.enumerated()
      .filter { !selectedStrokeIndices.contains($0.offset) }
      .map(\.element)
    let after = PKDrawing(strokes: remaining)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
    clearLassoSelection()
  }

  // MARK: - PKCanvasViewDelegate

  public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
    onDrawingChanged?()
  }

  // MARK: - Async functions

  func exportDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      let data = self.canvasView.drawing.dataRepresentation()
      let base64 = data.base64EncodedString()
      promise.resolve(base64)
    }
  }

  /// Renders the *whole page* — background backdrop, image layers, and drawing
  /// strokes together — not just `canvasView.drawing` in isolation. This is
  /// what backs both the hnote's cover thumbnail and each page's own preview,
  /// so it needs to show everything actually on the page.
  func exportPreview(scale: Double, promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      guard self.bounds.width > 0, self.bounds.height > 0 else {
        promise.reject("ERR_EMPTY_BOUNDS", "Page has no size yet")
        return
      }
      let format = UIGraphicsImageRendererFormat()
      format.scale = CGFloat(scale)
      format.opaque = true
      let renderer = UIGraphicsImageRenderer(bounds: self.bounds, format: format)
      let image = renderer.image { _ in
        self.drawHierarchy(in: self.bounds, afterScreenUpdates: true)
      }
      guard let pngData = image.pngData() else {
        promise.reject("ERR_PNG", "Failed to encode PNG")
        return
      }
      promise.resolve(pngData.base64EncodedString())
    }
  }

  func loadDrawing(base64: String, promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      guard let data = Data(base64Encoded: base64) else {
        promise.reject("ERR_BASE64", "Invalid base64 string")
        return
      }
      do {
        let drawing = try PKDrawing(data: data)
        self.canvasView.drawing = drawing
        promise.resolve(nil)
      } catch {
        promise.reject("ERR_LOAD", error.localizedDescription)
      }
    }
  }

  func clearDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.canvasView.drawing = PKDrawing()
      promise.resolve(nil)
    }
  }

  func undoDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.canvasView.undoManager?.undo()
      promise.resolve(nil)
    }
  }

  func redoDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.canvasView.undoManager?.redo()
      promise.resolve(nil)
    }
  }
}

/// Handle roles on a selected `ImageLayerView`.
/// - `close`: top-left X button — tap to deselect the image.
/// - `resizeCorner`: bottom-right — pan to resize (bottom and right edges move, top-left anchored).
/// - `resizeTop`: top edge center — pan to resize height from the top (bottom anchored).
/// - `resizeLeft`: left edge center — pan to resize width from the left (right anchored).
private enum ImageHandle: CaseIterable {
  case close, resizeCorner, resizeTop, resizeLeft

  /// Position as a unit fraction of the view's (unrotated) bounds — used to
  /// center each handle view at the right spot in `layoutSubviews`.
  var unitPoint: CGPoint {
    switch self {
    case .close:        return CGPoint(x: 0,   y: 0)
    case .resizeCorner: return CGPoint(x: 1,   y: 1)
    case .resizeTop:    return CGPoint(x: 0.5, y: 0)
    case .resizeLeft:   return CGPoint(x: 0,   y: 0.5)
    }
  }
}

private class HandleView: UIView {
  let handle: ImageHandle
  init(handle: ImageHandle) {
    self.handle = handle
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) {
    fatalError("HandleView does not support storyboard/XIB instantiation")
  }
}

/// A movable, resizable image on a page — GoodNotes-style: tap to select
/// (shows a border + handles), drag the body to move, drag a resize handle to
/// resize. Handles: top-left = X (deselect), bottom-right = resize corner,
/// top center = resize from top, left center = resize from left.
/// Positioned with manual `center`/`bounds.size`/`transform` (not Auto Layout)
/// so `center` and `bounds.size` track the unrotated geometry while `transform`
/// carries only the rotation angle.
///
/// Sits above `canvasView` in z-order; `hitTest` passes pencil touches straight
/// through — but `HnotePageView.hitTest` also explicitly routes pencil to the
/// canvas, so drawing is guaranteed even in edge cases.
@available(iOS 14.0, *)
private class ImageLayerView: UIView, UIGestureRecognizerDelegate {
  let imageId: String
  private let imageView = UIImageView()
  private var loadTask: URLSessionDataTask?
  private var loadedUrl: String = ""
  private var currentRotation: CGFloat = 0
  private var isInteracting = false
  private var lastAppliedRecord: HnoteImageRecord?

  /// (imageId, x, y, width, height, rotation) — normalized 0..1 page fractions,
  /// rotation in radians. Fired once per gesture, on `.ended`.
  var onTransformChanged: ((String, Double, Double, Double, Double, Double) -> Void)?

  /// Fired the moment this layer transitions from unselected to selected, so
  /// the owning `HnotePageView` can deselect every other image — only one
  /// image is selected at a time.
  var onRequestSelect: (() -> Void)?

  private var isSelected = false
  private var handleViews: [ImageHandle: HandleView] = [:]
  private let handleSize: CGFloat = 28
  private var bodyPan: UIPanGestureRecognizer!

  init(record: HnoteImageRecord) {
    self.imageId = record.id
    super.init(frame: .zero)
    imageView.contentMode = .scaleToFill
    imageView.clipsToBounds = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(imageView)
    NSLayoutConstraint.activate([
      imageView.topAnchor.constraint(equalTo: topAnchor),
      imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
      imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
      imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    setupGestures()
    setupSelectionHandles()
  }

  required init?(coder: NSCoder) {
    fatalError("ImageLayerView does not support storyboard/XIB instantiation")
  }

  /// Lets Apple Pencil touches pass through to whatever's behind this view
  /// (the page's `PKCanvasView`) instead of being swallowed here — image
  /// dragging is finger-only, drawing-over-images stays pencil-only.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    if let touches = event?.allTouches, touches.contains(where: { $0.type == .pencil }) {
      return nil
    }
    return super.hitTest(point, with: event)
  }

  private func setupGestures() {
    let fingerOnly: [NSNumber] = [UITouch.TouchType.direct.rawValue as NSNumber]
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    tap.allowedTouchTypes = fingerOnly
    tap.delegate = self
    addGestureRecognizer(tap)
    let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    pan.allowedTouchTypes = fingerOnly
    pan.delegate = self
    addGestureRecognizer(pan)
    bodyPan = pan
  }

  private func setupSelectionHandles() {
    let fingerOnly: [NSNumber] = [UITouch.TouchType.direct.rawValue as NSNumber]
    for kind in ImageHandle.allCases {
      let view = HandleView(handle: kind)
      view.backgroundColor = (kind == .close) ? UIColor.systemRed : .white
      view.layer.borderColor = UIColor.systemBlue.cgColor
      view.layer.borderWidth = 2
      view.layer.cornerRadius = handleSize / 2
      view.isHidden = true
      view.frame = CGRect(x: 0, y: 0, width: handleSize, height: handleSize)

      if kind == .close {
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: handleSize, height: handleSize))
        label.text = "×"
        label.textColor = .white
        label.font = .systemFont(ofSize: 16, weight: .bold)
        label.textAlignment = .center
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(label)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCloseTap))
        tap.allowedTouchTypes = fingerOnly
        view.addGestureRecognizer(tap)
      } else {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleResizePan(_:)))
        pan.allowedTouchTypes = fingerOnly
        view.addGestureRecognizer(pan)
      }

      addSubview(view)
      handleViews[kind] = view
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    for (kind, view) in handleViews {
      view.center = CGPoint(x: bounds.width * kind.unitPoint.x, y: bounds.height * kind.unitPoint.y)
    }
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    false // body tap/pan must not fire alongside scroll view's pan
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    // Body pan must not claim touches that start on a resize/close handle.
    guard gestureRecognizer === bodyPan else { return true }
    let point = touch.location(in: self)
    return !handleViews.values.contains { !$0.isHidden && $0.frame.contains(point) }
  }

  /// Tap-to-select, GoodNotes-style: an unselected image only shows its
  /// border/handles (and becomes movable/resizable/rotatable) after a tap.
  /// Tapping an already-selected image is a no-op — deselecting happens by
  /// tapping elsewhere on the page (`HnotePageView`'s `deselectOverlay`) or
  /// selecting a different image.
  @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
    guard !isSelected else { return }
    onRequestSelect?()
    setSelected(true)
  }

  func setSelected(_ selected: Bool) {
    guard isSelected != selected else { return }
    isSelected = selected
    layer.borderWidth = selected ? 2 : 0
    layer.borderColor = UIColor.systemBlue.cgColor
    for handle in handleViews.values { handle.isHidden = !selected }
  }

  /// Move/resize/rotate all require selection first — an unselected image
  /// only responds to the tap above.
  @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
    guard isSelected, let superview else { return }
    beginInteractionIfNeeded(gesture)
    let translation = gesture.translation(in: superview)
    center = CGPoint(x: center.x + translation.x, y: center.y + translation.y)
    gesture.setTranslation(.zero, in: superview)
    endInteractionIfNeeded(gesture)
  }

  @objc private func handleCloseTap() {
    setSelected(false)
  }

  /// Resizes by dragging one of the resize handles. `translation(in: self)` is
  /// already in this view's own (rotated) local coordinate space, so the
  /// width/height delta math never needs to account for `currentRotation` —
  /// only the center shift does, since `center` lives in the superview's space.
  @objc private func handleResizePan(_ gesture: UIPanGestureRecognizer) {
    guard isSelected, let handleView = gesture.view as? HandleView, let superview else { return }
    beginInteractionIfNeeded(gesture)
    let delta = gesture.translation(in: self)
    gesture.setTranslation(.zero, in: self)

    let minSide: CGFloat = 24
    let maxSide = max(superview.bounds.width, superview.bounds.height)
    var newWidth = bounds.width
    var newHeight = bounds.height
    var localShift = CGPoint.zero

    switch handleView.handle {
    case .close:
      break
    case .resizeCorner: // bottom-right: drag right/down to grow
      newWidth += delta.x
      newHeight += delta.y
      localShift = CGPoint(x: delta.x / 2, y: delta.y / 2)
    case .resizeTop: // top edge: drag up to grow, down to shrink
      newHeight -= delta.y
      localShift = CGPoint(x: 0, y: delta.y / 2)
    case .resizeLeft: // left edge: drag left to grow, right to shrink
      newWidth -= delta.x
      localShift = CGPoint(x: delta.x / 2, y: 0)
    }

    newWidth = newWidth.clamped(to: minSide...maxSide)
    newHeight = newHeight.clamped(to: minSide...maxSide)
    let rotatedShift = localShift.applying(CGAffineTransform(rotationAngle: currentRotation))

    bounds = CGRect(origin: .zero, size: CGSize(width: newWidth, height: newHeight))
    center = CGPoint(x: center.x + rotatedShift.x, y: center.y + rotatedShift.y)
    endInteractionIfNeeded(gesture)
  }

  private func beginInteractionIfNeeded(_ gesture: UIGestureRecognizer) {
    if gesture.state == .began { isInteracting = true }
  }

  /// Reports the final geometry once *every* active recognizer (body pan/pinch/
  /// rotation, or a corner handle's own pan) has settled — `state == .ended` can
  /// fire for one recognizer while another is still mid-gesture in a combined
  /// two-finger move, so this only reports (and clears `isInteracting`) once
  /// none remain active.
  private func endInteractionIfNeeded(_ gesture: UIGestureRecognizer) {
    guard gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed else { return }
    guard let superview else { return }
    let ownActive = gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } ?? false
    let handlesActive = handleViews.values.contains { handle in
      handle.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } ?? false
    }
    guard !ownActive, !handlesActive else { return }
    isInteracting = false
    reportTransform(pageBounds: superview.bounds)
  }

  private func reportTransform(pageBounds: CGRect) {
    guard pageBounds.width > 0, pageBounds.height > 0 else { return }
    let width = bounds.width / pageBounds.width
    let height = bounds.height / pageBounds.height
    let x = (center.x / pageBounds.width) - width / 2
    let y = (center.y / pageBounds.height) - height / 2

    // Keep our own record of "where this is" current immediately, rather than
    // waiting on the round-trip through RN's debounced PATCH — a device
    // rotation landing in that window would otherwise reproject from stale
    // (pre-gesture) geometry in `reapplyForBoundsChange`.
    lastAppliedRecord = HnoteImageRecord(
      id: imageId, url: loadedUrl, x: Double(x), y: Double(y),
      width: Double(width), height: Double(height), rotation: Double(currentRotation)
    )
    onTransformChanged?(imageId, Double(x), Double(y), Double(width), Double(height), Double(currentRotation))
  }

  /// Positions/sizes/rotates this layer from a record's normalized geometry,
  /// projected against the given page bounds.
  private func project(_ record: HnoteImageRecord, pageBounds: CGRect) {
    let width = pageBounds.width * record.width
    let height = pageBounds.height * record.height
    bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
    center = CGPoint(
      x: pageBounds.width * (record.x + record.width / 2),
      y: pageBounds.height * (record.y + record.height / 2)
    )
    currentRotation = CGFloat(record.rotation)
    transform = CGAffineTransform(rotationAngle: currentRotation)
  }

  /// Applies an incoming record's geometry/url, skipping the geometry write
  /// entirely while the user has their finger on this layer — an RN prop
  /// update racing a live drag would otherwise yank the image back mid-gesture.
  func apply(_ record: HnoteImageRecord, pageBounds: CGRect) {
    if !isInteracting {
      project(record, pageBounds: pageBounds)
      lastAppliedRecord = record
    }
    loadImage(from: record.url)
  }

  /// Re-derives this layer's on-screen frame from its last-known normalized
  /// geometry after the page's bounds change (e.g. device rotation) — `setImages`
  /// only re-runs when RN's `images` prop actually changes, so a bounds-only
  /// change needs its own re-projection path.
  func reapplyForBoundsChange(pageBounds: CGRect) {
    guard !isInteracting, let record = lastAppliedRecord else { return }
    project(record, pageBounds: pageBounds)
  }

  private func loadImage(from urlString: String) {
    guard urlString != loadedUrl else { return }
    loadedUrl = urlString
    loadTask?.cancel()
    guard let url = URL(string: urlString) else {
      imageView.image = nil
      return
    }
    let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
      guard let self, error == nil, let data, let image = UIImage(data: data) else { return }
      DispatchQueue.main.async {
        guard self.loadedUrl == urlString else { return }
        self.imageView.image = image
      }
    }
    loadTask = task
    task.resume()
  }
}

private extension CGFloat {
  // Explicit `Swift.min`/`Swift.max`: bare `min`/`max` inside a `CGFloat`
  // extension resolve to the type's own static `min`/`max` properties (the
  // representable-value bounds), not the global comparison functions.
  func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
    Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
  }
}

private extension UIColor {
  /// Parses "#RRGGBB" or "#RRGGBBAA" hex strings.
  convenience init?(hexString: String) {
    var hex = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
    hex = hex.replacingOccurrences(of: "#", with: "")
    guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
      return nil
    }
    let r, g, b, a: UInt64
    if hex.count == 8 {
      r = (value >> 24) & 0xFF
      g = (value >> 16) & 0xFF
      b = (value >> 8) & 0xFF
      a = value & 0xFF
    } else {
      r = (value >> 16) & 0xFF
      g = (value >> 8) & 0xFF
      b = value & 0xFF
      a = 0xFF
    }
    self.init(
      red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255,
      alpha: CGFloat(a) / 255
    )
  }
}
