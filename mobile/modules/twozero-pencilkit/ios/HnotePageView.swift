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

/// One page's drawing surface — extracted from the original standalone
/// `TwozeroPencilkitView` so `TwozeroHnoteGroundView` can own a whole
/// multi-page document (stacking N of these inside a native `UIScrollView`)
/// instead of RN rendering one `PencilKitView` per page itself. The
/// pen/eraser/lasso/undo/redo/export/import logic below is unchanged from
/// `TwozeroPencilkitView` — this is an extraction, not a rewrite.
@available(iOS 14.0, *)
internal class HnotePageView: UIView, PKCanvasViewDelegate {
  let pageId: String

  private let canvasView = PKCanvasView()
  private let eraserOverlay = UIView()
  private let lassoOverlay = UIView()
  private let lassoShapeLayer = CAShapeLayer()
  private var lassoPoints: [CGPoint] = []

  private var currentTool: String = "pen"
  private var currentColor: UIColor = .black
  private var currentStrokeWidth: CGFloat = 4.0

  /// Fired on every stroke add/erase — `TwozeroHnoteGroundView` forwards this
  /// up to RN as `onDrawingChanged({ pageId })` to drive debounced auto-save.
  var onDrawingChanged: (() -> Void)?

  init(pageId: String) {
    self.pageId = pageId
    super.init(frame: .zero)
    backgroundColor = .white
    setupCanvas()
    setupEraserOverlay()
    setupLassoOverlay()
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

  private func setupCanvas() {
    // .pencilOnly (Apple's recommended default) means finger touches on the canvas
    // are ignored rather than drawing — isScrollEnabled=false and disabling the
    // canvas's own pinch recognizer mean a finger touch isn't claimed by this view
    // at all, so it bubbles up to the Ground-level scroll view that owns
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

  func setTool(_ tool: String) {
    currentTool = tool
    applyTool()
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

  // MARK: - Lasso capture gesture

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
      captureLassoSelection()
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

  /// "Take a screenshot of the captured area, copy it" — computes the lasso
  /// polygon's bounding box in `lassoOverlay`'s coordinate space (the same as
  /// `canvasView`'s, since both are plain siblings filling this view's bounds —
  /// there's no zoom transform between them to account for), rasterizes just that
  /// region of the drawing, and places it on the system clipboard so it can be
  /// pasted into any app via the standard iOS long-press-to-paste menu.
  private func captureLassoSelection() {
    guard lassoPoints.count > 2 else { return }
    let xs = lassoPoints.map(\.x)
    let ys = lassoPoints.map(\.y)
    let overlayRect = CGRect(
      x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!
    )
    let drawingRect = overlayRect.intersection(canvasView.bounds)
    guard !drawingRect.isEmpty else { return }
    let image = canvasView.drawing.image(from: drawingRect, scale: UIScreen.main.scale)
    UIPasteboard.general.image = image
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

  func exportPreview(scale: Double, promise: Promise) {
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
