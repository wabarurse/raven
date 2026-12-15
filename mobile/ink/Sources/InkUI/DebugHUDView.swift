#if canImport(UIKit)
import UIKit
import InkCore

/// The debug HUD: fps, worst frame, dropped frames, zoom, camera centre and what the ink renderer drew. Refreshed a few times
/// a second by a timer that only runs while the HUD is visible (it costs nothing hidden).
final class DebugHUDView: UIView {
  private let label = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isHidden = true
    backgroundColor = UIColor(white: 0, alpha: 0.6)
    layer.cornerRadius = 8
    label.numberOfLines = 0
    label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    label.textColor = UIColor(white: 0.92, alpha: 1)
    label.accessibilityIdentifier = "ink-hud"
    addSubview(label)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  func update(_ d: DiagnosticsSnapshot, pageNumber: Int, touches t: TouchArbiterStatistics = TouchArbiterStatistics(), palmRadii: (Double, Double) = (0, 0)) {
    let f = d.frame
    let moving = f.fps > 0
    let line1 = moving
      ? String(format: "%3.0f fps  worst %.1f ms  work %.1f ms  dropped ", f.fps, f.worstIntervalMs, f.worstWorkMs) + "\(f.dropped)"
      : String(format: "idle  (last run: worst %.1f ms, work %.1f ms, dropped ", f.maxIntervalMs, f.maxWorkMs) + "\(f.dropped))"
    let line2 = String(format: "zoom %.3f (fit %.3f)  centre %.1f, %.1f", d.camera.zoom, d.limits.fitZoom, d.camera.centre.x, d.camera.centre.y)
    let line3 = "page \(pageNumber)/\(d.pageCount)  \(d.phase.rawValue)"
    let c = d.content
    let line4 = String(format: "ink: %d strokes, %d segments on view; drawn %d; gpu %.1f MB; union %@", c.strokes, c.segments, c.instancesDrawn, Double(c.gpuBytes) / 1_048_576, c.exactUnion ? "exact" : "off (simulator)")
    let line5 = String(format: "worst frame %.1f ms (run), %.1f ms work", f.maxIntervalMs, f.maxWorkMs)
    let p = d.pen
    let line6 = String(format: "pen: touch to present %.1f ms (worst %.1f), %.1f samples/frame, %d predicted", p.meanTouchToPresentMs, p.worstTouchToPresentMs, p.samplesPerFrame, p.predicted)
    let line7 = String(format: "pen path cpu %.2f ms/frame (worst %.2f), live %d segments", p.cpuMs, p.worstCpuMs, c.liveSegments)
    let e = d.eraser
    let line8 = String(format: "eraser: cpu %.2f ms/batch (worst %.2f), %d candidates, cut %d, removed %d, pieces %d", e.cpuMs, e.worstCpuMs, e.candidates, e.cut, e.removed, e.fragments)
    let line9 = String(format: "gpu edits %d, dead instances %d, page builds %d, compactions %d", c.editsApplied, c.deadInstances, c.rebuilds, c.compactions)
    let l = d.selection
    let line10 = String(
      format: "lasso: %d selected%@, layer %d instances; select %.2f ms, lift %.2f, drag %.2f (worst %.2f), drop %.2f ms (%d)",
      l.selected, l.lifted ? " (lifted)" : "", l.layerInstances, l.selectMs, l.liftMs, l.dragMs, l.dragWorstMs, l.dropMs, l.drops)
    let line11 = String(
      format: "images: %d on view (%d placeholders), %d in the notebook, %d selected; textures %d, %.1f of 192 MB, decoding %d, last decode %.1f ms; files %d, %.1f MB",
      c.images, c.imagePlaceholders, c.imagesInNotebook, l.images, c.imageTextures, Double(c.imageBytes) / 1_048_576, c.imagePending, c.imageDecodeMs, c.assetFiles,
      Double(c.assetBytes) / 1_048_576)
    let line12 = String(
      format: "pdf: %d pages on view, %d in the notebook; %d tiles drawn (%d stood in for a missing one); textures %d, %.1f of 160 MB; rasters %d running, %d waiting, last %.1f ms; %d failed",
      c.pdfPages, c.pdfPagesInNotebook, c.pdfTilesDrawn, c.pdfFallbacks, c.pdfTextures, Double(c.pdfBytes) / 1_048_576, c.pdfPending, c.pdfWaiting, c.pdfRasterMs, c.pdfFailures)
    let line13 = String(format: "app memory %.0f MB", Double(c.footprintBytes) / 1_048_576)
    // The radii the iPad reports, against the palm sizes (alone / pinching): what the palm rules are tuned on.
    let line14 = String(format: "touches: largest radius %.1f (palm %.0f alone, %.0f pinching), %d moving, %d palms, %d revived", t.largestRadius, palmRadii.0, palmRadii.1, t.mostMoving, t.palms, t.revived)
    label.text = [line1, line2, line3, line4, line5, line6, line7, line8, line9, line10, line11, line12, line13, line14].joined(separator: "\n")
    let size = label.sizeThatFits(CGSize(width: 480, height: 200))
    label.frame = CGRect(x: 8, y: 6, width: size.width, height: size.height)
    frame.size = CGSize(width: size.width + 16, height: size.height + 12)
  }
}
#endif
