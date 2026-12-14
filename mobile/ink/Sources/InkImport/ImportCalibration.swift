import Foundation
import InkCore

/// Every number the importer chooses, in one place (each has a test that names it).
public enum ImportCalibration {
  /// A ravenh page is `naturalWidth` points wide on the iPad it was written on (the iPad's shorter screen side minus the page's two 16 pt margins); the file does not
  /// record it. 788 = an 820 pt wide iPad. Used when neither the first page's preview nor the importing device says better.
  public static let defaultNaturalWidth = 788.0
  /// What a plausible natural width is (a 320 pt phone to a 1400 pt screen): a guess outside it is not believed.
  public static let plausibleNaturalWidth: ClosedRange<Double> = 300...1400
  /// What the importing device's own width may be to be believed (an iPad: a phone's strokes were not written on a phone-wide page).
  public static let plausibleDeviceWidth: ClosedRange<Double> = 640...1400
  /// A ravenh preview PNG is exported at scale 2 of the page bounds, so its pixel width is twice the natural width.
  public static let previewScale = 2.0
  /// The width of a ravenink page: strokes are converted so a page keeps its proportions (k = pageWidth / naturalWidth).
  public static var pageWidth: Double { PageSize.standard.x }
  public static var pageSize: Vec2 { PageSize.standard }
  /// How wide PencilKit DRAWS a point of brush `size` (its `PKStrokePoint.size` is not the drawn width), measured against `PKDrawing.image` on a horizontal line
  /// (`CalibrationTests`): the pen (and monoline, fountain pen) draws `2 size - 4` points (never thinner than half the size: a hairline), the marker 0.48 size,
  /// the pencil about 1.7 size. Force is not applied again: the size already carries it.
  public static func drawnDiameter(ink: ImportedInkKind, size: Double) -> Double {
    switch ink {
    case .marker: return 0.48 * size
    case .pencil: return 1.7 * size
    case .pen, .other: return max(2 * size - 4, 0.5 * size)
    }
  }
  /// PencilKit's marker is a chisel: an ellipse of `markerThin × size.width` by `markerLong × size.height` turned by the pen's azimuth, so how wide it draws
  /// depends on the angle between the azimuth and the way the stroke moves (`CalibrationTests`, measured on `PKDrawing.image`: size 20 draws 9.8 pt when it moves
  /// along the azimuth, 26.5 pt across it, 20.2 pt at 45°). The round ink of ravenink takes the width across the motion at each point.
  public static let markerThin = 0.49
  public static let markerLong = 1.35
  public static func markerDiameter(width: Double, height: Double, azimuth: Double, motion: Double?) -> Double {
    let a = markerThin * width, b = markerLong * height
    guard let motion else { return ((a * a + b * b) / 2).squareRoot() }
    let c = cos(azimuth - motion), s = sin(azimuth - motion)
    return ((a * c) * (a * c) + (b * s) * (b * s)).squareRoot()
  }
  /// PencilKit's marker is translucent; ravenink's ink has an alpha, composed per stroke by the engine.
  public static let markerAlpha = 0.35
  /// Points closer than this to the last kept one (page units) are dropped: far below what the pen's own fit tolerance would keep.
  public static let minimumNodeSpacing = 0.12
  /// The smallest radius a node may have (the engine's own floor).
  public static let minimumRadius = 0.03
  /// The longest side of one imported page of an infinite canvas (page units); a canvas beyond it is tiled into several pages.
  public static let maximumPageSide = 16_000.0
  /// Room round the content of an infinite canvas, as a fraction of the page width (ravenh's own export margin).
  public static let infiniteMargin = 0.06
  /// A paged page's ink may overshoot the page by this much before the page grows (page units).
  public static let overshootTolerance = 1.0
  /// JPEG quality of a background raster (ravenink's scans use 0.85).
  public static let backgroundQuality = 0.92
  /// A page with a background raster may not grow past this (the PDF page road's own limit).
  public static let maximumBackgroundSide = 3200.0
}
