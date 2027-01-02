#if canImport(UIKit)
import UIKit
import InkAsk
import InkCore
import InkRender

/// What a card's chrome looks like on the paper it floats over: the same tones as the app's own chrome, dark or light with the paper.
struct AskCardPalette {
  let header: UIColor
  let line: UIColor
  let text: UIColor
  let muted: UIColor

  static func forPaper(dark: Bool) -> AskCardPalette {
    dark ? AskCardPalette(header: UIColor(white: 0.08, alpha: 1), line: UIColor(white: 0.24, alpha: 1), text: .white, muted: UIColor(white: 0.62, alpha: 1))
         : AskCardPalette(header: UIColor(white: 0.95, alpha: 1), line: UIColor(white: 0.80, alpha: 1), text: UIColor(white: 0.07, alpha: 1), muted: UIColor(white: 0.42, alpha: 1))
  }
}

/// The corner that resizes a card: two short diagonal lines, a pan changes the card's size, VoiceOver adjusts it up and down.
private final class AskResizeGrip: UIView {
  var onPan: ((UIPanGestureRecognizer) -> Void)?
  var onAdjust: ((Int) -> Void)?
  var color = UIColor.gray { didSet { setNeedsDisplay() } }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(panned(_:))))
    isAccessibilityElement = true
    accessibilityLabel = "resize card"
    accessibilityTraits = .adjustable
    accessibilityIdentifier = "ask-card-resize"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  @objc private func panned(_ pan: UIPanGestureRecognizer) { onPan?(pan) }
  override func accessibilityIncrement() { onAdjust?(1) }
  override func accessibilityDecrement() { onAdjust?(-1) }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    context.setStrokeColor(color.cgColor)
    context.setLineWidth(1.5)
    context.setLineCap(.round)
    for inset in [CGFloat(6), 12] {
      context.move(to: CGPoint(x: bounds.maxX - 5, y: bounds.maxY - inset - 3))
      context.addLine(to: CGPoint(x: bounds.maxX - inset - 3, y: bounds.maxY - 5))
    }
    context.strokePath()
  }
}

/// One card as the glass shows it: a header to drag it by (its name, collapse, delete), the paper the answer is drawn on by the card's own renderer, one short line
/// of status under it, a corner to resize, and, collapsed, a small circle. All of it is in view points; `AskController` places it from the camera every frame.
///
/// It is a subview of the notebook's view, above the page, so a touch on it never reaches the page's recognizers (the notebook screen says no to them), and a Pencil stroke
/// on a card writes nothing on the page below. Everything outside its frame is the page's, as before.
final class AskCardView: UIView, UIContextMenuInteractionDelegate {
  static let headerHeight: CGFloat = 36
  static let footerHeight: CGFloat = 26
  static let circleSize: CGFloat = 44
  static let cornerRadius: CGFloat = 12

  let cardID: UUID
  var onDelete: (() -> Void)?
  var onToggle: (() -> Void)?
  var onTap: (() -> Void)?
  /// The header or the circle is dragged: the translation since the drag began, in the superview's points.
  var onDrag: ((CGPoint, UIGestureRecognizer.State) -> Void)?
  /// The corner is dragged: the card's new drawing width in points (from the width when the drag began), and the state.
  var onResize: ((CGFloat, UIGestureRecognizer.State) -> Void)?
  /// VoiceOver adjusts the size: up or down one step.
  var onAdjust: ((Int) -> Void)?

  private let shell = UIView()
  private let header = UIView()
  private let titleLabel = UILabel()
  private let collapseButton = UIButton(type: .system)
  private let deleteButton = UIButton(type: .system)
  let contentView = MetalNotebookView()
  private let footer = UILabel()
  private let grip = AskResizeGrip()
  private let circle = UIButton(type: .system)
  private var renderer: NotebookRenderer?
  private var palette = AskCardPalette.forPaper(dark: true)
  private var resizeStartWidth: CGFloat = 0
  private(set) var isCollapsed = false
  private var footerShown = false

  init(cardID: UUID) {
    self.cardID = cardID
    super.init(frame: .zero)
    build()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  // MARK: Building

  private func build() {
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.32
    layer.shadowRadius = 10
    layer.shadowOffset = CGSize(width: 0, height: 4)
    accessibilityIdentifier = "ask-card"
    accessibilityContainerType = .semanticGroup

    shell.layer.cornerRadius = Self.cornerRadius
    shell.layer.cornerCurve = .continuous
    shell.layer.masksToBounds = true
    shell.layer.borderWidth = 1
    addSubview(shell)
    let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    shell.addGestureRecognizer(tap)

    titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
    titleLabel.accessibilityIdentifier = "ask-card-title"
    header.addSubview(titleLabel)
    configure(collapseButton, symbol: "minus", label: "collapse card", identifier: "ask-card-collapse", action: #selector(toggleTapped))
    configure(deleteButton, symbol: "xmark", label: "delete card", identifier: "ask-card-delete", action: #selector(deleteTapped))
    header.addSubview(collapseButton)
    header.addSubview(deleteButton)
    header.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
    shell.addSubview(contentView)
    shell.addSubview(header)
    contentView.isOpaque = true
    contentView.isUserInteractionEnabled = true
    contentView.isAccessibilityElement = true
    contentView.accessibilityIdentifier = "ask-card-drawing"

    footer.font = .systemFont(ofSize: 12)
    footer.lineBreakMode = .byTruncatingTail
    footer.accessibilityIdentifier = "ask-card-status"
    shell.addSubview(footer)

    grip.onPan = { [weak self] pan in self?.resized(pan) }
    grip.onAdjust = { [weak self] step in self?.onAdjust?(step) }
    shell.addSubview(grip)

    circle.layer.cornerRadius = Self.circleSize / 2
    circle.layer.borderWidth = 1
    circle.setImage(UIImage(systemName: "text.bubble", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
    circle.addTarget(self, action: #selector(toggleTapped), for: .touchUpInside)
    circle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
    circle.addInteraction(UIContextMenuInteraction(delegate: self))
    circle.accessibilityIdentifier = "ask-card-circle"
    circle.isHidden = true
    circle.layer.shadowColor = UIColor.black.cgColor
    circle.layer.shadowOpacity = 0.3
    circle.layer.shadowRadius = 6
    circle.layer.shadowOffset = CGSize(width: 0, height: 2)
    addSubview(circle)
    applyPalette()
  }

  private func configure(_ button: UIButton, symbol: String, label: String, identifier: String, action: Selector) {
    button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)), for: .normal)
    button.accessibilityLabel = label
    button.accessibilityIdentifier = identifier
    button.addTarget(self, action: action, for: .touchUpInside)
  }

  private func applyPalette() {
    shell.backgroundColor = palette.header
    shell.layer.borderColor = palette.line.cgColor
    header.backgroundColor = palette.header
    titleLabel.textColor = palette.text
    collapseButton.tintColor = palette.muted
    deleteButton.tintColor = palette.muted
    footer.textColor = palette.muted
    footer.backgroundColor = palette.header
    grip.color = palette.muted
    circle.tintColor = palette.text
    circle.backgroundColor = palette.header
    circle.layer.borderColor = palette.line.cgColor
  }

  // MARK: What it shows

  /// Title, status line and the paper's tone: cheap, called whenever the card's state changes.
  func show(title: String, status: String?, summary: String, darkPaper: Bool) {
    palette = AskCardPalette.forPaper(dark: darkPaper)
    applyPalette()
    titleLabel.text = title
    let shown = status.map { !$0.isEmpty } ?? false
    if shown != footerShown { footerShown = shown; setNeedsLayout() }
    let thinking = status == "thinking…"
    footer.text = status
    footer.isHidden = !shown
    if thinking {
      if footer.layer.animation(forKey: "pulse") == nil {
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        footer.layer.add(pulse, forKey: "pulse")
      }
    } else {
      footer.layer.removeAnimation(forKey: "pulse")
    }
    accessibilityLabel = summary
    circle.accessibilityLabel = summary + ", collapsed"
    circle.accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "open", actionHandler: { [weak self] _ in self?.onToggle?(); return true }),
      UIAccessibilityCustomAction(name: "delete", actionHandler: { [weak self] _ in self?.onDelete?(); return true }),
    ]
    contentView.accessibilityLabel = summary
  }

  /// Puts the card where the camera says: `drawing` is the drawing area in the superview's points (the header sits above it, the status line under it).
  func place(drawing: CGRect, collapsed: Bool) {
    if collapsed != isCollapsed {
      isCollapsed = collapsed
      shell.isHidden = collapsed
      circle.isHidden = !collapsed
      isAccessibilityElement = false
      accessibilityElements = collapsed ? [circle] : [titleLabel, collapseButton, deleteButton, contentView, footer, grip]
    }
    if collapsed {
      frame = CGRect(x: drawing.minX, y: drawing.minY - Self.headerHeight, width: Self.circleSize, height: Self.circleSize)
      circle.frame = bounds
      layer.shadowOpacity = 0
    } else {
      let footerHeight = footerShown ? Self.footerHeight : 0
      frame = CGRect(x: drawing.minX, y: drawing.minY - Self.headerHeight, width: drawing.width, height: Self.headerHeight + drawing.height + footerHeight)
      layer.shadowOpacity = 0.32
      layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.cornerRadius).cgPath
    }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !isCollapsed else { return }
    shell.frame = bounds
    header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
    let buttonWidth: CGFloat = 40
    deleteButton.frame = CGRect(x: bounds.width - buttonWidth, y: 0, width: buttonWidth, height: Self.headerHeight)
    collapseButton.frame = CGRect(x: bounds.width - 2 * buttonWidth, y: 0, width: buttonWidth, height: Self.headerHeight)
    titleLabel.frame = CGRect(x: 14, y: 0, width: max(bounds.width - 2 * buttonWidth - 20, 0), height: Self.headerHeight)
    titleLabel.isHidden = titleLabel.frame.width < 40
    let footerHeight = footerShown ? Self.footerHeight : 0
    contentView.frame = CGRect(x: 0, y: Self.headerHeight, width: bounds.width, height: max(bounds.height - Self.headerHeight - footerHeight, 0))
    footer.frame = CGRect(x: 12, y: bounds.height - footerHeight, width: max(bounds.width - 24, 0), height: footerHeight)
    let gripSize: CGFloat = 30
    grip.frame = CGRect(x: bounds.width - gripSize, y: Self.headerHeight + contentView.bounds.height - gripSize, width: gripSize, height: gripSize)
  }

  /// A touch on the shell is the card's, never the page's; the circle takes its own.
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.contains(point) }

  // MARK: Drawing the answer

  /// Draws the card's paper and its ink, with the card's own renderer (made on the first call): `height` card units tall, 360 wide, over the view's whole size.
  func render(context: MetalContext, store: StrokeStore, paper: RGBA, height: Double) {
    guard !isCollapsed, window != nil, contentView.bounds.width > 1, contentView.bounds.height > 1 else { return }
    if renderer == nil {
      context.configure(contentView.metalLayer)
      renderer = try? NotebookRenderer.inkRenderer(context: context, strokes: store, ground: paper)
    }
    contentView.layoutIfNeeded()
    let page = Page(id: PageID(cardID), size: Vec2(AskCardMetrics.width, height), paper: PaperSpec(fill: paper, ruling: .none))
    let layout = NotebookLayout(pages: [page], metrics: LayoutMetrics(pageGap: 0, topPadding: 0, bottomPadding: 0))
    let size = contentView.bounds.size
    let camera = Camera(centre: Vec2(AskCardMetrics.width / 2, height / 2), zoom: Double(size.width) / AskCardMetrics.width, viewport: Vec2(Double(size.width), Double(size.height)))
    renderer?.render(scene: NotebookScene(pages: [page], layout: layout), camera: camera, into: contentView.metalLayer)
  }

  // MARK: Touches

  @objc private func tapped() { onTap?() }
  @objc private func toggleTapped() { onToggle?() }
  @objc private func deleteTapped() { onDelete?() }

  @objc private func dragged(_ pan: UIPanGestureRecognizer) {
    onDrag?(pan.translation(in: superview), pan.state)
  }

  private func resized(_ pan: UIPanGestureRecognizer) {
    if pan.state == .began { resizeStartWidth = bounds.width }
    onResize?(resizeStartWidth + pan.translation(in: self).x, pan.state)
  }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
    UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      UIMenu(children: [
        UIAction(title: "Open", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in self?.onToggle?() },
        UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self?.onDelete?() },
      ])
    }
  }
}
#endif
