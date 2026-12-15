#if canImport(UIKit)
import UIKit
import QuartzCore

/// A view whose layer is a CAMetalLayer, kept at the screen's native pixel size. It draws
/// nothing by itself: the notebook renderer presents into its layer when the view controller's
/// display link asks.
final class MetalNotebookView: UIView {
  override class var layerClass: AnyClass { CAMetalLayer.self }

  var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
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
