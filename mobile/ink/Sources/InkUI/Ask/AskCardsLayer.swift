#if canImport(UIKit)
import UIKit

/// Where the cards live: a view over the page that is its own size and takes no touch anywhere but on a card. A touch outside every card goes through it, to the
/// page, as if it were not there; a touch on a card stays on the card (the notebook screen does not hand it to the page's recognizers).
final class AskCardsLayerView: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self ? nil : hit
  }
}

/// The lines from the lassoed areas to their cards, under the cards. It takes no touch.
final class AskConnectorsView: UIView {
  private var lines: [UUID: (line: CAShapeLayer, dot: CAShapeLayer)] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// The line of card `id` from `dot` to `end` (this view's points), in the paper's tone; nil takes it away.
  func show(_ id: UUID, from dot: CGPoint?, to end: CGPoint?, darkPaper: Bool) {
    guard let dot, let end else {
      lines[id]?.line.isHidden = true
      lines[id]?.dot.isHidden = true
      return
    }
    let pair = lines[id] ?? makePair(id)
    let color = UIColor(white: darkPaper ? 1 : 0, alpha: darkPaper ? 0.7 : 0.6).cgColor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let path = UIBezierPath()
    path.move(to: dot)
    path.addLine(to: end)
    pair.line.path = path.cgPath
    pair.line.strokeColor = color
    pair.dot.path = UIBezierPath(ovalIn: CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8)).cgPath
    pair.dot.fillColor = color
    pair.line.isHidden = false
    pair.dot.isHidden = false
    CATransaction.commit()
  }

  func remove(_ id: UUID) {
    guard let pair = lines.removeValue(forKey: id) else { return }
    pair.line.removeFromSuperlayer()
    pair.dot.removeFromSuperlayer()
  }

  private func makePair(_ id: UUID) -> (line: CAShapeLayer, dot: CAShapeLayer) {
    let line = CAShapeLayer()
    line.fillColor = nil
    line.lineWidth = 1.5
    line.lineCap = .round
    let dot = CAShapeLayer()
    dot.strokeColor = nil
    layer.addSublayer(line)
    layer.addSublayer(dot)
    lines[id] = (line, dot)
    return (line, dot)
  }
}
#endif
