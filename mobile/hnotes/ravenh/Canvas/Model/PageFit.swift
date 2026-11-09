import CoreGraphics

/// The paged notebook's resting fit (canvas feedback round 3: "the top of the
/// page aligning with the bottom of the bar"; round 4: "smaller min page size
/// (smaller width) … the side edges don't need to"). The fully zoomed-out page
/// is the FIT: `minimumPageWidthFraction` of the viewport's width, centred
/// across with equal side margins (GoodNotes' zoomed-out look), its top right
/// under the tool bar (no gap above the first page), and a pinch past it
/// rubber-bands back. Pure geometry, so the ground view and the unit tests
/// share one formula.
///
/// A page's natural (zoom 1) width is fixed per device (`stableContentWidth −
/// 2 × pageMargin`: ink is stored in those coordinates and must not move on
/// rotation), so the fit is a zoom, not a layout width: viewport ÷ natural.
/// It changes with the viewport — portrait ⇄ landscape, Stage Manager, iPad vs
/// iPhone — and `zoomAfterResize` says where a resize leaves the page.
enum PageFit {
  /// The fully zoomed-out page's width as a fraction of the viewport's width
  /// (the rest is split into two equal side margins). Tune here: 1 = edge to
  /// edge (round 3), 0.82 (round 4) was "still too big" (2026-11-09), so the
  /// zoomed-out page is now clearly smaller.
  static let minimumPageWidthFraction: CGFloat = 0.65

  /// The zoom at which a page of `pageWidth` natural points is
  /// `minimumPageWidthFraction` of `viewportWidth` wide.
  static func zoom(viewportWidth: CGFloat, pageWidth: CGFloat) -> CGFloat {
    guard viewportWidth > 0, pageWidth > 0 else { return 1 }
    return viewportWidth * minimumPageWidthFraction / pageWidth
  }

  /// The baked zoom after the viewport's width changes: a page resting at the
  /// old fit (or with no fit yet — the first layout) re-fits to the new width;
  /// a zoomed-in page keeps its zoom unless that is now below the fit; never
  /// past `maxZoom`.
  static func zoomAfterResize(committed: CGFloat, previousFit: CGFloat?, newFit: CGFloat, maxZoom: CGFloat) -> CGFloat {
    let wasAtFit = previousFit.map { committed <= $0 + 0.001 } ?? true
    let target = wasAtFit ? newFit : Swift.max(committed, newFit)
    return Swift.min(target, Swift.max(maxZoom, newFit))
  }

  /// Top of page `index` in laid-out points: the first page starts at 0 (flush
  /// under the bar), each later one a page plus one gap further down.
  static func pageTop(index: Int, pageHeight: CGFloat, gap: CGFloat) -> CGFloat {
    CGFloat(index) * (pageHeight + gap)
  }

  /// The paged document's insets for a content of `size` in a viewport of
  /// `viewport`: centred on the width it does not fill (at the fit, and a pinch
  /// below it on its way back), TOP-aligned on the height (a short document hangs from the
  /// bar; the slack goes below it).
  static func insets(content size: CGSize, viewport: CGSize) -> (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
    let dx = Swift.max(viewport.width - size.width, 0) / 2
    let dy = Swift.max(viewport.height - size.height, 0)
    return (0, dx, dy, dx)
  }
}
