#if canImport(UIKit)
import UIKit

/// The lassoed area while the question bar is open: a soft fill and a dashed outline over the page, following pan, zoom and a turned screen (the points
/// come in already through the camera). It takes no touch: the page under it is still his to write on and move.
final class AskAreaMarkView: UIView {
  private let fill = CAShapeLayer()
  private let outline = CAShapeLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
    fill.strokeColor = nil
    outline.fillColor = nil
    outline.lineWidth = 1.5
    outline.lineDashPattern = [7, 5]
    outline.lineJoin = .round
    layer.addSublayer(fill)
    layer.addSublayer(outline)
    isAccessibilityElement = true
    accessibilityIdentifier = "ask-area"
    accessibilityLabel = "the area being asked about"
    isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// The outline in this view's points; nil takes the mark away. White on dark paper, dark on light (a white frame is invisible on white).
  func show(polygon: [CGPoint]?, darkPaper: Bool) {
    guard let polygon, polygon.count >= 3 else {
      isHidden = true
      return
    }
    let path = UIBezierPath()
    path.move(to: polygon[0])
    for point in polygon.dropFirst() { path.addLine(to: point) }
    path.close()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let ink: CGFloat = darkPaper ? 1 : 0
    fill.fillColor = UIColor(white: ink, alpha: darkPaper ? 0.04 : 0.05).cgColor
    outline.strokeColor = UIColor(white: ink, alpha: darkPaper ? 0.85 : 0.7).cgColor
    fill.path = path.cgPath
    outline.path = path.cgPath
    CATransaction.commit()
    isHidden = false
  }
}
#endif
