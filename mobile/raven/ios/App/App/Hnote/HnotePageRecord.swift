import Foundation

/// Minimal per-page data crossing the bridge for `TwozeroHnoteGroundView`'s
/// `pages` — just enough to identify, order and draw pages. Built from the
/// plugin call's JSON by `HnoteCanvasPlugin`; missing or null fields take the
/// defaults below (the web side sends `''` for "none", as it did under Expo).
internal struct HnotePageRecord {
  var id: String = ""

  /// PDF-import backdrop for this page, or `""` if the page has none.
  var backgroundUrl: String = ""

  /// Local file URL of this page's saved PencilKit drawing, or `""` if the
  /// page has never been saved. The page loads and renders this itself (see
  /// `HnotePageView.setDrawingUrl`) so strokes are on screen the moment the
  /// page paints, instead of a later imperative round-trip.
  var drawingUrl: String = ""

  /// Procedural page template: "blank" | "dark" | "grid" | "lined". Ignored
  /// when `backgroundUrl` (a PDF import) is set — the imported page covers it.
  /// Drawn natively by `TemplateBackgroundView` (no PNG asset, crisp at any zoom).
  var template: String = "blank"

  /// Movable/resizable image layers on this page.
  var images: [HnoteImageRecord] = []

  init(json: [String: Any]) {
    id = json["id"] as? String ?? ""
    backgroundUrl = json["backgroundUrl"] as? String ?? ""
    drawingUrl = json["drawingUrl"] as? String ?? ""
    template = json["template"] as? String ?? "blank"
    images = (json["images"] as? [[String: Any]] ?? []).map(HnoteImageRecord.init(json:))
  }
}

/// One movable, resizable, rotatable image layer on a page. x/y/width/height are
/// normalized 0..1 fractions of the page's rendered size (top-left anchored),
/// rotation is radians — matches `internal/hnotes/service.go`'s `HnotePageImage` DTO.
internal struct HnoteImageRecord: Equatable {
  var json: [String: Any] { ["id": id, "url": url, "x": x, "y": y, "width": width, "height": height, "rotation": rotation] }
  var id: String = ""
  var url: String = ""
  var x: Double = 0
  var y: Double = 0
  var width: Double = 0
  var height: Double = 0
  var rotation: Double = 0

  init(id: String, url: String, x: Double, y: Double, width: Double, height: Double, rotation: Double) {
    self.id = id
    self.url = url
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.rotation = rotation
  }

  init(json: [String: Any]) {
    id = json["id"] as? String ?? ""
    url = json["url"] as? String ?? ""
    x = (json["x"] as? NSNumber)?.doubleValue ?? 0
    y = (json["y"] as? NSNumber)?.doubleValue ?? 0
    width = (json["width"] as? NSNumber)?.doubleValue ?? 0
    height = (json["height"] as? NSNumber)?.doubleValue ?? 0
    rotation = (json["rotation"] as? NSNumber)?.doubleValue ?? 0
  }
}
