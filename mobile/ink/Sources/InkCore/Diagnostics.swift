import Foundation

/// What the ink renderer did for the last frame, for the HUD and the test readout. Strokes and
/// segments are those of the pages in view; `instancesDrawn` is what was sent to the GPU (less than
/// the segments at high zoom, where the cells out of view are culled); `gpuBytes` is every page buffer
/// kept resident (at most a handful of pages, not the notebook).
public struct ContentStatistics: Equatable {
  public var strokes = 0
  public var segments = 0
  public var instancesDrawn = 0
  public var gpuBytes = 0
  public var residentPages = 0
  /// Segments of the live stroke drawn this frame (included in `instancesDrawn`).
  public var liveSegments = 0
  /// Instances in the page buffers that nothing draws any more (strokes erased or cut), until the idle compaction frees them.
  public var deadInstances = 0
  /// Whole-page buffer builds since launch (the first of each page; an edit never causes one), compactions, edits replayed.
  public var rebuilds = 0
  public var compactions = 0
  public var editsApplied = 0
  /// Images drawn this frame (the pages in view), how many of them stood in a placeholder because their texture was not ready, the textures
  /// resident and their bytes (mips included), decodes under way, and the milliseconds the last decode took.
  public var images = 0
  public var imagePlaceholders = 0
  public var imageTextures = 0
  public var imageBytes = 0
  public var imagePending = 0
  public var imageDecodeMs = 0.0
  /// The notebook's image files (distinct pictures) and their bytes on disk, images in the notebook, and the app's memory footprint in bytes.
  public var assetFiles = 0
  public var assetBytes = 0
  public var imagesInNotebook = 0
  public var footprintBytes = 0
  /// PDF pages drawn this frame (the pages in view), the tiles drawn over their whole-page rasters, the tiles of another level that stood in for a
  /// missing one, the textures resident (whole pages and tiles) and their bytes, rasters under way and waiting, the milliseconds of the last
  /// one, the rasters that failed, and the PDF pages in the notebook.
  public var pdfPages = 0
  public var pdfTilesDrawn = 0
  public var pdfFallbacks = 0
  public var pdfTextures = 0
  public var pdfBytes = 0
  public var pdfPending = 0
  public var pdfWaiting = 0
  public var pdfRasterMs = 0.0
  public var pdfFailures = 0
  public var pdfPagesInNotebook = 0
  /// PDF pages this frame drew with no raster at all (white paper), the frames that had one or more (since launch), the rasters made and the textures
  /// evicted since launch: a steady scroll should make white frames none and rasters about one per page that comes in.
  public var pdfBlankPages = 0
  public var pdfWhiteFrames = 0
  public var pdfRasters = 0
  public var pdfEvictions = 0
  public var pdfPeakBytes = 0
  /// Strokes are composited as the exact union of their segments (framebuffer fetch; off on the iOS Simulator).
  public var exactUnion = false

  public init() {}

  /// The sum of what two kinds of content report (the images and the ink): every count adds; the union flag is the renderer's.
  public mutating func add(_ other: ContentStatistics) {
    strokes += other.strokes
    segments += other.segments
    instancesDrawn += other.instancesDrawn
    gpuBytes += other.gpuBytes
    residentPages = max(residentPages, other.residentPages)
    liveSegments += other.liveSegments
    deadInstances += other.deadInstances
    rebuilds += other.rebuilds
    compactions += other.compactions
    editsApplied += other.editsApplied
    exactUnion = exactUnion || other.exactUnion
    images += other.images
    imagePlaceholders += other.imagePlaceholders
    imageTextures += other.imageTextures
    imageBytes += other.imageBytes
    imagePending += other.imagePending
    imageDecodeMs = max(imageDecodeMs, other.imageDecodeMs)
    pdfPages += other.pdfPages
    pdfTilesDrawn += other.pdfTilesDrawn
    pdfFallbacks += other.pdfFallbacks
    pdfTextures += other.pdfTextures
    pdfBytes += other.pdfBytes
    pdfPending += other.pdfPending
    pdfWaiting += other.pdfWaiting
    pdfRasterMs = max(pdfRasterMs, other.pdfRasterMs)
    pdfFailures += other.pdfFailures
    pdfBlankPages += other.pdfBlankPages
    pdfWhiteFrames = max(pdfWhiteFrames, other.pdfWhiteFrames)
    pdfRasters = max(pdfRasters, other.pdfRasters)
    pdfEvictions = max(pdfEvictions, other.pdfEvictions)
    pdfPeakBytes = max(pdfPeakBytes, other.pdfPeakBytes)
  }
}

/// A flat, parseable line of everything a reviewer or a UI test wants to read: camera, notebook,
/// movement and frame statistics. `key=value` pairs separated by spaces, no spaces inside values.
public struct DiagnosticsSnapshot: Equatable {
  public var camera: Camera
  public var limits: CameraLimits
  public var pageCount: Int
  public var phase: MovementPhase
  public var pull: Double
  public var frame: FrameSnapshot
  public var content: ContentStatistics
  public var pen: PenPathSnapshot
  public var eraser: EraserSnapshot
  public var selection: SelectionSnapshot
  /// The template string of the page nearest the screen centre, and of pages added next.
  public var template: String
  public var newPageTemplate: String

  public init(camera: Camera, limits: CameraLimits, pageCount: Int, phase: MovementPhase, pull: Double, frame: FrameSnapshot, content: ContentStatistics = ContentStatistics(), pen: PenPathSnapshot = .empty, eraser: EraserSnapshot = .empty, selection: SelectionSnapshot = .empty, template: String = "", newPageTemplate: String = "") {
    self.camera = camera
    self.limits = limits
    self.pageCount = pageCount
    self.phase = phase
    self.pull = pull
    self.frame = frame
    self.content = content
    self.pen = pen
    self.eraser = eraser
    self.selection = selection
    self.template = template
    self.newPageTemplate = newPageTemplate
  }

  public var readout: String {
    func f(_ v: Double, _ digits: Int = 3) -> String { String(format: "%.\(digits)f", v) }
    return [
      "zoom=\(f(camera.zoom, 4))",
      "fit=\(f(limits.fitZoom, 4))",
      "maxzoom=\(f(limits.maxZoom, 4))",
      "centre=\(f(camera.centre.x, 2)),\(f(camera.centre.y, 2))",
      "viewport=\(f(camera.viewport.x, 1))x\(f(camera.viewport.y, 1))",
      "content=\(f(limits.content.width, 1))x\(f(limits.content.height, 1))",
      "pages=\(pageCount)",
      "phase=\(phase.rawValue)",
      "pull=\(f(pull, 2))",
      "frames=\(frame.frames)",
      "fps=\(f(frame.fps, 0))",
      "worstMs=\(f(frame.maxIntervalMs, 1))",
      "workMs=\(f(frame.maxWorkMs, 1))",
      "dropped=\(frame.dropped)",
      "strokes=\(content.strokes)",
      "segments=\(content.segments)",
      "drawn=\(content.instancesDrawn)",
      "gpuBytes=\(content.gpuBytes)",
      "union=\(content.exactUnion ? 1 : 0)",
      "images=\(content.images)",
      "imgPlaceholders=\(content.imagePlaceholders)",
      "imgTextures=\(content.imageTextures)",
      "imgBytes=\(content.imageBytes)",
      "imgPending=\(content.imagePending)",
      "imgDecodeMs=\(f(content.imageDecodeMs, 1))",
      "pdfPages=\(content.pdfPages)",
      "pdfTiles=\(content.pdfTilesDrawn)",
      "pdfFallbacks=\(content.pdfFallbacks)",
      "pdfTextures=\(content.pdfTextures)",
      "pdfBytes=\(content.pdfBytes)",
      "pdfPending=\(content.pdfPending)",
      "pdfWaiting=\(content.pdfWaiting)",
      "pdfRasterMs=\(f(content.pdfRasterMs, 1))",
      "pdfFailures=\(content.pdfFailures)",
      "pdfTotal=\(content.pdfPagesInNotebook)",
      "pdfWhite=\(content.pdfWhiteFrames)",
      "pdfRasters=\(content.pdfRasters)",
      "pdfEvictions=\(content.pdfEvictions)",
      "pdfPeakBytes=\(content.pdfPeakBytes)",
      "assetFiles=\(content.assetFiles)",
      "assetBytes=\(content.assetBytes)",
      "imagesTotal=\(content.imagesInNotebook)",
      "footprintMB=\(f(Double(content.footprintBytes) / 1_048_576, 1))",
      "live=\(content.liveSegments)",
      "penFrames=\(pen.frames)",
      "penCpuMs=\(f(pen.cpuMs, 3))",
      "penWorstCpuMs=\(f(pen.worstCpuMs, 3))",
      "penSamples=\(f(pen.samplesPerFrame, 1))",
      "penPredicted=\(pen.predicted)",
      "touchToPresentMs=\(f(pen.meanTouchToPresentMs, 1))",
      "dead=\(content.deadInstances)",
      "rebuilds=\(content.rebuilds)",
      "compactions=\(content.compactions)",
      "edits=\(content.editsApplied)",
      "eraserBatches=\(eraser.batches)",
      "eraserCpuMs=\(f(eraser.cpuMs, 3))",
      "eraserWorstCpuMs=\(f(eraser.worstCpuMs, 3))",
      "eraserCandidates=\(eraser.candidates)",
      "eraserCut=\(eraser.cut)",
      "eraserRemoved=\(eraser.removed)",
      "eraserFragments=\(eraser.fragments)",
      "selected=\(selection.selected)",
      "selImages=\(selection.images)",
      "selLifted=\(selection.lifted ? 1 : 0)",
      "selLayer=\(selection.layerInstances)",
      "selBox=\(selection.box.map { "\(f($0.minX + selection.boxOrigin.x, 2)),\(f($0.minY + selection.boxOrigin.y, 2)),\(f($0.width, 2)),\(f($0.height, 2))" } ?? "none")",
      "selectMs=\(f(selection.selectMs, 3))",
      "liftMs=\(f(selection.liftMs, 3))",
      "dragMs=\(f(selection.dragMs, 3))",
      "dragWorstMs=\(f(selection.dragWorstMs, 3))",
      "dropMs=\(f(selection.dropMs, 3))",
      "drops=\(selection.drops)",
      "template=\(template.isEmpty ? "-" : template)",
      "newtemplate=\(newPageTemplate.isEmpty ? "-" : newPageTemplate)",
    ].joined(separator: " ")
  }

  /// The inverse, for tests (the UI tests carry their own copy: they cannot link this module).
  public static func parse(_ readout: String) -> [String: String] {
    var out: [String: String] = [:]
    for part in readout.split(separator: " ") {
      let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
      if kv.count == 2 { out[kv[0]] = kv[1] }
    }
    return out
  }
}
