import Foundation
import PencilKit
import UIKit
import InkImport

/// Three notebooks the way ravenh stores them (real `PKDrawing` data made here), for the UI tests (`-RAVENINK_FAKE_HNOTES 1`): the importer reads them through the same
/// `HnoteSource` seam as the server. "Maths" 2 pages (50 strokes), "Sketches" pinned with a marker stroke and a picture, "Canvas" infinite (5 strokes far apart).
enum GeneratedHnotes {
  static let date = Date(timeIntervalSince1970: 1_700_000_000)

  static func source() -> HnoteSource {
    let source = GeneratedHnoteSource()
    func page(_ id: String, _ position: Int, _ template: String, images: [HnoteImageDTO] = []) -> HnotePageDTO {
      HnotePageDTO(id: id, position: position, drawingUrl: "d", previewUrl: nil, backgroundUrl: nil, template: template, images: images, createdAt: date, updatedAt: date)
    }
    let maths = "11111111-1111-4111-8111-111111111111", sketches = "22222222-2222-4222-8222-222222222222", canvas = "33333333-3333-4333-8333-333333333333"
    source.hnotes = [
      HnoteDTO(id: maths, title: "Maths", isPinned: false, layout: "pages", createdAt: date, updatedAt: date.addingTimeInterval(10), pages: [page("m1", 0, "grid-dark"), page("m2", 1, "grid-dark")]),
      HnoteDTO(id: sketches, title: "Sketches", isPinned: true, layout: "pages", createdAt: date, updatedAt: date.addingTimeInterval(20),
               pages: [page("s1", 0, "blank", images: [HnoteImageDTO(id: "pic", x: 0.1, y: 0.1, width: 0.3, height: 0.2, rotation: 0, url: nil)])]),
      HnoteDTO(id: canvas, title: "Canvas", isPinned: false, layout: "infinite", createdAt: date, updatedAt: date.addingTimeInterval(30), pages: [page("c1", 0, "grid-dark")]),
    ]
    source.blobs["api/hnotes/\(maths)/pages/m1/blobs/drawing"] = drawing(strokes: 40)
    source.blobs["api/hnotes/\(maths)/pages/m2/blobs/drawing"] = drawing(strokes: 10)
    source.blobs["api/hnotes/\(sketches)/pages/s1/blobs/drawing"] = drawing(strokes: 11, marker: true)
    source.blobs["api/hnotes/\(sketches)/pages/s1/blobs/images/pic"] = picture()
    source.blobs["api/hnotes/\(canvas)/pages/c1/blobs/drawing"] = wideDrawing()
    return source
  }

  static func drawing(strokes count: Int, marker: Bool = false) -> Data {
    var strokes: [PKStroke] = (0..<count).map { i in
      let y = 40 + CGFloat(i % 20) * 40, x = 30 + CGFloat(i / 20) * 200
      return stroke((0..<24).map { j in CGPoint(x: x + CGFloat(j) * 6, y: y + sin(CGFloat(j) / 3) * 8) }, type: .pen, color: .white)
    }
    if marker { strokes.append(stroke((0..<20).map { CGPoint(x: 60 + CGFloat($0) * 10, y: 500) }, type: .marker, size: 14, color: .yellow)) }
    return PKDrawing(strokes: strokes).dataRepresentation()
  }

  static func wideDrawing() -> Data {
    let spots: [CGPoint] = [CGPoint(x: -900, y: -700), CGPoint(x: 100, y: 100), CGPoint(x: 2200, y: 300), CGPoint(x: 400, y: 3000), CGPoint(x: 3000, y: 3500)]
    return PKDrawing(strokes: spots.map { p in stroke((0..<16).map { CGPoint(x: p.x + CGFloat($0) * 8, y: p.y + CGFloat($0 % 4) * 6) }, type: .pen, color: .white) }).dataRepresentation()
  }

  static func stroke(_ points: [CGPoint], type: PKInk.InkType, size: CGFloat = 4, color: UIColor) -> PKStroke {
    let controls = points.enumerated().map { i, p in
      PKStrokePoint(location: p, timeOffset: TimeInterval(i) * 0.004, size: CGSize(width: size, height: size), opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2)
    }
    return PKStroke(ink: PKInk(type, color: color), path: PKStrokePath(controlPoints: controls, creationDate: date))
  }

  static func picture() -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80))
    return renderer.pngData { ctx in
      UIColor.systemTeal.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
    }
  }
}

final class GeneratedHnoteSource: HnoteSource {
  var hnotes: [HnoteDTO] = []
  var blobs: [String: Data] = [:]
  func snapshot() async throws -> [HnoteDTO] { hnotes }
  func data(of blob: HnoteBlob) async throws -> Data? { blobs[blob.path] }
}
