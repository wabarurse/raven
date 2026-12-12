#if canImport(UIKit)
import UIKit
import QuartzCore

/// A view whose layer is a CAMetalLayer, kept at the screen's native pixel size. It draws
/// nothing by itself: the notebook renderer presents into its layer when the view controller's
/// display link asks.
final class MetalNotebookView: UIView {
  override class var layerClass: AnyClass { CAMetalLayer.self }

  var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

  /// Two drawables shorten the queue between the CPU and the glass by a frame (the latency policy's choice).
  var maximumDrawableCount: Int {
    get { metalLayer.maximumDrawableCount }
    set { metalLayer.maximumDrawableCount = min(max(newValue, 2), 3) }
  }
  /// Called after every layout with the new size in points (rotation, split view, first layout).
  var onLayout: ((CGSize) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    isMultipleTouchEnabled = true
    metalLayer.isOpaque = true
    metalLayer.maximumDrawableCount = 3
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateDrawableSize()
    onLayout?(bounds.size)
  }

  /// No stock edit action (Select All, Paste, ...) is ever offered on the canvas: its only menu is the lasso's own (`SelectionEditMenu`).
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateDrawableSize()
  }

  private func updateDrawableSize() {
    let scale = window?.screen.scale ?? max(traitCollection.displayScale, 2)
    metalLayer.contentsScale = scale
    let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
  }
}
#endif
