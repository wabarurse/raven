import Foundation

/// A flat, parseable line of everything a reviewer or a UI test wants to read: camera, notebook,
/// movement and frame statistics. `key=value` pairs separated by spaces, no spaces inside values.
public struct DiagnosticsSnapshot: Equatable {
  public var camera: Camera
  public var limits: CameraLimits
  public var pageCount: Int
  public var phase: MovementPhase
  public var pull: Double
  public var frame: FrameSnapshot
  /// The template string of the page nearest the screen centre, and of pages added next.
  public var template: String
  public var newPageTemplate: String

  public init(camera: Camera, limits: CameraLimits, pageCount: Int, phase: MovementPhase, pull: Double, frame: FrameSnapshot,
              template: String = "", newPageTemplate: String = "") {
    self.camera = camera
    self.limits = limits
    self.pageCount = pageCount
    self.phase = phase
    self.pull = pull
    self.frame = frame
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
