import Foundation

/// One page of a PDF the notebook keeps: the PDF's asset (the SHA-256 of its file, stored once per notebook like a picture) and the
/// page's index in it (0-based). Many pages of a notebook name the same asset, one index each.
public struct PDFPageRef: Hashable, CustomStringConvertible {
  public let asset: AssetID
  public let index: Int

  public init(asset: AssetID, index: Int) {
    self.asset = asset
    self.index = max(index, 0)
  }

  public var description: String { "\(asset)#\(index)" }
}

/// How big an imported PDF page is in the notebook, and how it is seen. Pure numbers: the CoreGraphics side measures the PDF
/// (`PDFImporter`) and hands the box and rotation here.
public enum PDFPageSizing {
  /// A page unit is a PDF point (1/72 inch), as for every other page (Letter is 612 x 792): a PDF page keeps its own size.
  /// A page whose longer side is outside this range (a postage stamp, a plotter sheet) is scaled uniformly into it, so the pen,
  /// the grid and the fit stay in a range a hand can use; the PDF is drawn scaled to fill the page exactly.
  public static let longerSideRange: ClosedRange<Double> = 200...3200

  /// The page's size from its crop box (width, height in points, before rotation) and the page's own rotation in degrees (a multiple of 90,
  /// clockwise, as the PDF stores it): a quarter turn swaps the sides. Degenerate boxes become a Letter page.
  public static func pageSize(boxWidth: Double, boxHeight: Double, rotation: Int) -> Vec2 {
    guard boxWidth.isFinite, boxHeight.isFinite, boxWidth > 0.5, boxHeight > 0.5 else { return PageSize.standard }
    let turns = ((rotation % 360) + 360) % 360
    var size = (turns == 90 || turns == 270) ? Vec2(boxHeight, boxWidth) : Vec2(boxWidth, boxHeight)
    let longer = max(size.x, size.y)
    let wanted = min(max(longer, longerSideRange.lowerBound), longerSideRange.upperBound)
    if wanted != longer { size = size * (wanted / longer) }
    return size
  }
}

/// What import learned of one page of a PDF.
public struct PDFPageInfo: Equatable {
  /// The page's size in page units (crop box, rotation applied, within `PDFPageSizing.longerSideRange`).
  public let size: Vec2
  public init(size: Vec2) { self.size = size }
}
