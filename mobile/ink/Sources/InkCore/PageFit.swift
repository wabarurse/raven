import Foundation

/// How much of the screen's width the page takes when the notebook is fully zoomed out (the fit).
///
/// ravenh's rule (`Canvas/Model/PageFit.swift`, owner round 4: "still too big" at 0.82, so 0.65):
/// the fit page is `minimumPageWidthFraction` of the viewport's width, centred, the rest split
/// into two equal side margins. ravenink opened edge to edge (1.0), so on an 834 pt wide iPad
/// the page was 834 pt wide where ravenh's is 542 pt. Same constant, same number here.
///
/// The fraction lives in `LayoutMetrics.fitWidthFraction` (so a test or a later step can ask for
/// another), and `CameraLimits` turns it into the fit zoom. Zoom limits stay relative to the fit:
/// the minimum is the fit, the maximum `CameraLimits.maxZoomFactor` times it.
public enum PageFit {
  /// The fully zoomed-out page's width as a fraction of the viewport's width.
  public static let minimumPageWidthFraction = 0.65

  /// Screen points per page unit at which a content `contentWidth` units wide is `fraction` of
  /// `viewportWidth` wide (1 when either is unknown).
  public static func zoom(viewportWidth: Double, contentWidth: Double, fraction: Double = minimumPageWidthFraction) -> Double {
    guard viewportWidth > 0, contentWidth > 0, fraction > 0 else { return 1 }
    return viewportWidth * fraction / contentWidth
  }
}
