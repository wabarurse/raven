import CoreGraphics

/// A page-relative grid: a fixed number of square cells across the page, so
/// the grid zooms WITH the page (its pitch is a fraction of the page width,
/// never a screen-point constant) and every zoom shows the same cells, as in
/// GoodNotes. The cell count is the parameter; rows follow from the page's
/// height at the same pitch. Pure value type — tile threads and exporters
/// share it.
struct PageGrid: Equatable {
  /// Cells across the page width (fractional counts are fine — the last
  /// column is simply cut by the page edge, as in the sample).
  var cellsAcross: CGFloat
  /// Line width as a fraction of the page width.
  var lineWidthFraction: CGFloat

  /// The user's GoodNotes sample: ≈ 37.4 × 48.4 cells on a Letter page,
  /// 2 px lines on a 1688 px-wide page.
  static let goodNotes = PageGrid(cellsAcross: 37.4, lineWidthFraction: 2.0 / 1688.0)
  /// Thinnest line ever drawn (points), so a zoomed-out grid never vanishes.
  static let minimumLineWidth: CGFloat = 0.5

  init(cellsAcross: CGFloat, lineWidthFraction: CGFloat = PageGrid.goodNotes.lineWidthFraction) {
    self.cellsAcross = max(cellsAcross, 1)
    self.lineWidthFraction = max(lineWidthFraction, 0)
  }

  /// Distance between lines for a page (or canvas unit) `pageWidth` wide.
  func pitch(pageWidth: CGFloat) -> CGFloat { max(pageWidth, 0.0001) / cellsAcross }

  func lineWidth(pageWidth: CGFloat) -> CGFloat { max(pageWidth * lineWidthFraction, Self.minimumLineWidth) }

  /// How many cells a page of `size` holds (width × height, fractional).
  func cells(pageSize size: CGSize) -> (across: CGFloat, down: CGFloat) {
    let p = pitch(pageWidth: size.width)
    return (size.width / p, size.height / p)
  }

  /// Line positions inside `[start, end]` on the lattice `phase + k·pitch`.
  func lines(from start: CGFloat, to end: CGFloat, phase: CGFloat, pageWidth: CGFloat) -> [CGFloat] {
    let pitch = pitch(pageWidth: pageWidth)
    guard end >= start else { return [] }
    var position = phase + floor((start - phase) / pitch) * pitch
    if position < start - 0.0001 { position += pitch }
    var result: [CGFloat] = []
    while position <= end + 0.0001 { result.append(position); position += pitch }
    return result
  }
}
