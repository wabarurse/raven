import UIKit

/// What sits under the ink on a page: a fill and a ruling. Built from the
/// stored template string ("blank", "grid", "lined", "dark", "grid-dark", …)
/// by `PageBackground(template:)` — the one factory that parses that format,
/// so views and exporters never re-derive it.
struct PageBackground: Equatable {
  enum Ruling: Equatable {
    case none
    case grid(PageGrid)
    /// Horizontal rules only, at the grid's pitch.
    case lined(PageGrid)
  }

  let template: String
  let isDark: Bool
  let ruling: Ruling
  let fill: UIColor
  /// A plain CGColor snapshot: drawn from CATiledLayer tile threads.
  let lineColor: CGColor

  init(template raw: String, grid: PageGrid = .goodNotes, palette: CanvasPalette = .standard) {
    let template = raw.isEmpty ? "blank" : raw
    self.template = template
    isDark = template == "dark" || template.hasSuffix("-dark")
    let pattern = template == "dark" ? "blank" : (template.hasSuffix("-dark") ? String(template.dropLast("-dark".count)) : template)
    switch pattern {
    case "grid": ruling = .grid(grid)
    case "lined": ruling = .lined(grid)
    default: ruling = .none
    }
    fill = isDark ? palette.pageDark : palette.pageLight
    lineColor = (isDark ? palette.gridLineDark : palette.gridLineLight).cgColor
  }

  static func == (a: PageBackground, b: PageBackground) -> Bool {
    a.template == b.template && a.ruling == b.ruling && a.fill == b.fill && a.lineColor == b.lineColor
  }

  /// Paints the ruling over `rect` (page coordinates). `pageWidth` is the
  /// width the grid is relative to (the page, or an infinite canvas's unit,
  /// both at the current zoom); `phase` anchors the lattice (the canvas origin
  /// on an infinite canvas, the page's top-left otherwise). Pure, thread-safe.
  func drawRuling(in rect: CGRect, context: CGContext, pageWidth: CGFloat, phase: CGPoint = .zero) {
    let grid: PageGrid
    let vertical: Bool
    switch ruling {
    case .none: return
    case .grid(let g): grid = g; vertical = true
    case .lined(let g): grid = g; vertical = false
    }
    let width = grid.lineWidth(pageWidth: pageWidth)
    // Pad by half a line so a line straddling a tile edge is drawn on both tiles.
    let r = rect.insetBy(dx: -width, dy: -width)
    let path = CGMutablePath()
    if vertical {
      for x in grid.lines(from: r.minX, to: r.maxX, phase: phase.x, pageWidth: pageWidth) {
        path.move(to: CGPoint(x: x, y: r.minY)); path.addLine(to: CGPoint(x: x, y: r.maxY))
      }
    }
    for y in grid.lines(from: r.minY, to: r.maxY, phase: phase.y, pageWidth: pageWidth) {
      path.move(to: CGPoint(x: r.minX, y: y)); path.addLine(to: CGPoint(x: r.maxX, y: y))
    }
    context.saveGState()
    context.setStrokeColor(lineColor)
    context.setLineWidth(width)
    context.addPath(path)
    context.strokePath()
    context.restoreGState()
  }
}
