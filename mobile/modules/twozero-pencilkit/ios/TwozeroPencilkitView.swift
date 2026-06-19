import ExpoModulesCore
import PencilKit
import UIKit

/// A `UIPanGestureRecognizer` that only begins for Apple Pencil touches — used by
/// the eraser and lasso overlays so a finger drag (reserved for the RN-level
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

@available(iOS 16.0, *)
public class TwozeroPencilkitView: ExpoView, PKCanvasViewDelegate, UIEditMenuInteractionDelegate {
  // This view just draws ink at whatever size RN lays it out at — zoom/pan over
  // the whole multi-page document is owned at the RN level, not per-page here.
  private let canvasView = PKCanvasView()
  private let eraserOverlay = UIView()
  private let lassoOverlay = UIView()
  private let lassoShapeLayer = CAShapeLayer()
  private var lassoPoints: [CGPoint] = []

  // A lasso selection persists (visible, bounded) until the user drags it,
  // taps it for a Copy/Cut/Screenshot menu, or taps elsewhere to deselect — it
  // does not vanish on release like a one-shot capture.
  private var selectedStrokes: [PKStroke] = []
  private var selectionBounds: CGRect = .zero
  private let selectionPreviewView = UIImageView()
  private let selectionBorderLayer = CAShapeLayer()
  private lazy var editMenuInteraction = UIEditMenuInteraction(delegate: self)

  private var currentTool: String = "pen"
  private var currentColor: UIColor = .black
  private var currentStrokeWidth: CGFloat = 4.0

  let onDrawingChanged = EventDispatcher()

  required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    // The slide's gray viewport backdrop, visible around the white page — matches
    // the RN-side `styles.slide` background.
    backgroundColor = UIColor(hexString: "#171717")
    setupCanvas()
    setupEraserOverlay()
    setupLassoOverlay()
    setupSelectionOverlay()
    setupUndoGesture()
    applyTool()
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

  private func setupCanvas() {
    // .pencilOnly (Apple's recommended default) means finger touches on the canvas
    // are ignored rather than drawing — isScrollEnabled=false and disabling the
    // canvas's own pinch recognizer mean a finger touch isn't claimed by this view
    // at all, so it bubbles up to the RN-level pinch/pan gesture handler that owns
    // zooming/panning the whole document.
    canvasView.drawingPolicy = .pencilOnly
    canvasView.isScrollEnabled = false
    canvasView.pinchGestureRecognizer?.isEnabled = false
    canvasView.backgroundColor = .white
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
  /// exposed selection introspection — so a persistent, draggable, menu-able
  /// selection needs its own gesture-driven lasso instead of the native tool.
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

    // A tap anywhere else on the lasso surface (i.e. not on the selection
    // overlay itself, which sits in front and would catch the touch first)
    // deselects, merging the lifted strokes back unchanged.
    let deselectTap = UITapGestureRecognizer(target: self, action: #selector(handleDeselectTap))
    lassoOverlay.addGestureRecognizer(deselectTap)
  }

  /// The floating "selection" — a rendered snapshot of just the lifted strokes,
  /// draggable (pan) to move them and tappable (menu) for Copy/Cut/Screenshot.
  /// Frame-based, not Auto Layout, since it needs to move freely during drag.
  private func setupSelectionOverlay() {
    selectionPreviewView.isHidden = true
    selectionPreviewView.contentMode = .scaleToFill
    selectionPreviewView.isUserInteractionEnabled = true
    addSubview(selectionPreviewView)

    selectionBorderLayer.strokeColor = UIColor.systemBlue.cgColor
    selectionBorderLayer.fillColor = nil
    selectionBorderLayer.lineWidth = 1.5
    selectionBorderLayer.lineDashPattern = [4, 3]
    selectionPreviewView.layer.addSublayer(selectionBorderLayer)

    let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSelectionPan(_:)))
    selectionPreviewView.addGestureRecognizer(pan)

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleSelectionTap))
    selectionPreviewView.addGestureRecognizer(tap)

    selectionPreviewView.addInteraction(editMenuInteraction)
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    eraserOverlay.frame = bounds
    lassoOverlay.frame = bounds
  }

  // MARK: - Tool application

  /// Whole-stroke eraser is intentionally NOT PKEraserTool: Apple's eraser only
  /// trims/masks the part of a stroke under the touch, but GoodNotes-style erasing
  /// removes the entire stroke on contact. We achieve that by disabling PKCanvasView's
  /// own drawing while "eraser" is active and hit-testing strokes ourselves instead.
  private func applyTool() {
    if currentTool != "lasso" {
      dismissSelection(restoring: true)
    }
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
      canvasView.tool = PKInkingTool(.pen, color: currentColor, width: currentStrokeWidth)
    }
  }

  // MARK: - Prop handlers

  public func setTool(_ tool: String) {
    currentTool = tool
    applyTool()
  }

  public func setColor(_ hex: String) {
    currentColor = UIColor(hexString: hex) ?? .black
    applyTool()
  }

  public func setStrokeWidth(_ width: Double) {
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
      lassoPoints = [point]
      updateLassoPath()
    case .changed:
      lassoPoints.append(point)
      updateLassoPath()
    case .ended:
      selectStrokesInLasso()
      lassoPoints = []
      updateLassoPath()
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

  /// Bounding-box-overlap test (not full point-in-polygon) — a reasonable v1: any
  /// stroke whose render bounds intersects the lasso loop's bounding box is
  /// selected. Lifts the matched strokes out of the live drawing into the
  /// floating selection overlay instead of rasterizing-and-discarding, since a
  /// GoodNotes-style lasso keeps the selection alive until the user acts on it.
  private func selectStrokesInLasso() {
    guard lassoPoints.count > 2 else { return }
    let xs = lassoPoints.map(\.x)
    let ys = lassoPoints.map(\.y)
    let loopBounds = CGRect(
      x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!
    )

    let before = canvasView.drawing
    var matched: [PKStroke] = []
    var remaining: [PKStroke] = []
    for stroke in before.strokes {
      if stroke.renderBounds.intersects(loopBounds) {
        matched.append(stroke)
      } else {
        remaining.append(stroke)
      }
    }
    guard !matched.isEmpty else { return }

    let after = PKDrawing(strokes: remaining)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
    presentSelection(strokes: matched)
  }

  private func presentSelection(strokes: [PKStroke]) {
    selectedStrokes = strokes
    let bounds = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
    selectionBounds = bounds
    selectionPreviewView.image = PKDrawing(strokes: strokes).image(
      from: bounds, scale: UIScreen.main.scale
    )
    selectionPreviewView.frame = bounds
    selectionBorderLayer.frame = CGRect(origin: .zero, size: bounds.size)
    selectionBorderLayer.path = UIBezierPath(rect: selectionBorderLayer.bounds).cgPath
    selectionPreviewView.isHidden = false
  }

  /// `restoring: true` merges the lifted strokes back into the live drawing
  /// unchanged (deselect, or switching tools mid-selection); `restoring: false`
  /// discards them for good (Cut — the caller already copied them to the
  /// pasteboard first).
  private func dismissSelection(restoring: Bool) {
    if restoring, !selectedStrokes.isEmpty {
      let before = canvasView.drawing
      let after = PKDrawing(strokes: before.strokes + selectedStrokes)
      canvasView.drawing = after
      registerDrawingUndo(from: before, to: after)
    }
    selectedStrokes = []
    selectionBounds = .zero
    selectionPreviewView.isHidden = true
    selectionPreviewView.image = nil
  }

  @objc private func handleDeselectTap(_ gesture: UITapGestureRecognizer) {
    dismissSelection(restoring: true)
  }

  // MARK: - Selection drag (move)

  @objc private func handleSelectionPan(_ gesture: UIPanGestureRecognizer) {
    let translation = gesture.translation(in: self)
    switch gesture.state {
    case .began, .changed:
      selectionPreviewView.frame = selectionBounds.offsetBy(dx: translation.x, dy: translation.y)
    case .ended:
      commitSelectionMove(by: translation)
    default: // .cancelled, .failed
      selectionPreviewView.frame = selectionBounds
    }
  }

  /// `PKStroke` has no public "translate" API, so a move is rebuilt point by
  /// point: every recorded `PKStrokePoint` on the path is re-created at its
  /// offset location, preserving size/opacity/force/azimuth/altitude/timeOffset
  /// — the same kind of manual stroke manipulation the custom eraser already
  /// relies on, since neither tool has an Apple-provided shortcut.
  private func commitSelectionMove(by translation: CGPoint) {
    guard translation != .zero else {
      dismissSelection(restoring: true)
      return
    }

    let movedStrokes = selectedStrokes.map { stroke -> PKStroke in
      let movedPoints = stroke.path.map { point in
        PKStrokePoint(
          location: CGPoint(x: point.location.x + translation.x, y: point.location.y + translation.y),
          timeOffset: point.timeOffset,
          size: point.size,
          opacity: point.opacity,
          force: point.force,
          azimuth: point.azimuth,
          altitude: point.altitude
        )
      }
      let movedPath = PKStrokePath(controlPoints: movedPoints, creationDate: stroke.path.creationDate)
      return PKStroke(ink: stroke.ink, path: movedPath, transform: stroke.transform, mask: stroke.mask)
    }

    let before = canvasView.drawing
    let after = PKDrawing(strokes: before.strokes + movedStrokes)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)

    selectedStrokes = []
    selectionBounds = .zero
    selectionPreviewView.isHidden = true
    selectionPreviewView.image = nil
  }

  // MARK: - Selection tap menu (Copy / Cut / Screenshot)

  @objc private func handleSelectionTap(_ gesture: UITapGestureRecognizer) {
    let location = gesture.location(in: selectionPreviewView)
    let configuration = UIEditMenuConfiguration(identifier: nil, sourcePoint: location)
    editMenuInteraction.presentEditMenu(with: configuration)
  }

  public func editMenuInteraction(
    _ interaction: UIEditMenuInteraction,
    menuFor configuration: UIEditMenuConfiguration,
    suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    let copy = UIAction(title: "Copy") { [weak self] _ in self?.copySelection() }
    let cut = UIAction(title: "Cut") { [weak self] _ in self?.cutSelection() }
    let screenshot = UIAction(title: "Screenshot") { [weak self] _ in self?.screenshotSelection() }
    return UIMenu(children: [copy, cut, screenshot])
  }

  /// Vector strokes only, transparent background — pastes cleanly onto another
  /// page/app without carrying along the white page underneath it.
  private func copySelection() {
    guard !selectedStrokes.isEmpty else { return }
    UIPasteboard.general.image = PKDrawing(strokes: selectedStrokes).image(
      from: selectionBounds, scale: UIScreen.main.scale
    )
  }

  private func cutSelection() {
    guard !selectedStrokes.isEmpty else { return }
    copySelection()
    dismissSelection(restoring: false)
  }

  /// Unlike Copy (vector strokes only, transparent background), Screenshot
  /// captures the live view hierarchy — ink plus the white page background,
  /// i.e. "what you see" — cropped to the selection's bounds. The dashed
  /// selection border is UI chrome, not content, so it's hidden for the snapshot.
  private func screenshotSelection() {
    guard !selectionBounds.isEmpty else { return }
    selectionBorderLayer.isHidden = true
    let renderer = UIGraphicsImageRenderer(bounds: CGRect(origin: .zero, size: selectionBounds.size))
    let image = renderer.image { context in
      context.cgContext.translateBy(x: -selectionBounds.origin.x, y: -selectionBounds.origin.y)
      self.drawHierarchy(in: self.bounds, afterScreenUpdates: true)
    }
    selectionBorderLayer.isHidden = false
    UIPasteboard.general.image = image
  }

  // MARK: - PKCanvasViewDelegate

  public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
    onDrawingChanged([:])
  }

  // MARK: - Async functions

  public func exportDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      let data = self.canvasView.drawing.dataRepresentation()
      let base64 = data.base64EncodedString()
      promise.resolve(base64)
    }
  }

  public func exportPreview(scale: Double, promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      let drawing = self.canvasView.drawing
      let bounds = drawing.bounds.isEmpty
        ? CGRect(origin: .zero, size: self.canvasView.bounds.size)
        : drawing.bounds
      let image = drawing.image(from: bounds, scale: CGFloat(scale))
      guard let pngData = image.pngData() else {
        promise.reject("ERR_PNG", "Failed to encode PNG")
        return
      }
      promise.resolve(pngData.base64EncodedString())
    }
  }

  public func loadDrawing(base64: String, promise: Promise) {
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

  public func clearDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.canvasView.drawing = PKDrawing()
      promise.resolve(nil)
    }
  }

  public func undoDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.canvasView.undoManager?.undo()
      promise.resolve(nil)
    }
  }

  public func redoDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.canvasView.undoManager?.redo()
      promise.resolve(nil)
    }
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
