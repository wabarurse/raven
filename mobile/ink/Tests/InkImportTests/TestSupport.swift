import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import InkCore
import InkLibrary
@testable import InkImport

/// A PNG of a flat colour (a picture, a page background raster, a preview).
func makePNG(width: Int, height: Int, gray: CGFloat = 0.5) -> Data {
  let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.setFillColor(CGColor(red: gray, green: gray, blue: 0.9, alpha: 1))
  ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
  let out = NSMutableData()
  let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return out as Data
}

func tempDirectory(_ name: String = "import") -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("ravenink-\(name)-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

let t0 = Date(timeIntervalSince1970: 1_700_000_000)

func page(_ id: String, position: Int = 0, drawing: Bool = true, preview: Bool = false, background: Bool = false, template: String = "grid-dark", images: [HnoteImageDTO] = []) -> HnotePageDTO {
  HnotePageDTO(
    id: id, position: position, drawingUrl: drawing ? "u" : nil, previewUrl: preview ? "u" : nil, backgroundUrl: background ? "u" : nil, template: template, images: images,
    createdAt: t0.addingTimeInterval(Double(position)), updatedAt: t0)
}

func image(_ id: String, x: Double = 0.1, y: Double = 0.2, w: Double = 0.4, h: Double = 0.2, rotation: Double = 0) -> HnoteImageDTO {
  HnoteImageDTO(id: id, x: x, y: y, width: w, height: h, rotation: rotation, url: "u")
}

/// The server, as a dictionary: snapshot + blobs by path. Records every request (a read-only importer makes only these two kinds).
final class FakeHnoteSource: HnoteSource {
  var hnotes: [HnoteDTO]
  var blobs: [String: Data] = [:]
  private(set) var requested: [String] = []
  var snapshotError: Error?
  var failBlob: ((HnoteBlob) -> Error?)?

  init(hnotes: [HnoteDTO] = []) { self.hnotes = hnotes }

  func put(_ blob: HnoteBlob, _ data: Data) { blobs[blob.path] = data }

  func snapshot() async throws -> [HnoteDTO] {
    if let snapshotError { throw snapshotError }
    return hnotes
  }

  func data(of blob: HnoteBlob) async throws -> Data? {
    requested.append(blob.path)
    if let error = failBlob?(blob) { throw error }
    return blobs[blob.path]
  }
}

extension HnoteBundle {
  static func simple(_ hnote: HnoteDTO, drawings: [String: Data] = [:], previewPixels: (Int, Int)? = nil) -> HnoteBundle {
    var blobs: [String: HnotePageBlobs] = [:]
    for p in hnote.pages { blobs[p.id] = HnotePageBlobs(drawing: drawings[p.id]) }
    return HnoteBundle(hnote: hnote, blobs: blobs, previewPixels: previewPixels.map { (width: $0.0, height: $0.1) })
  }
}

/// Plain-value decoder for tests that do not need PencilKit: the data is a JSON list of strokes.
struct ScriptedDecoder: DrawingDecoder {
  var drawing: DecodedDrawing
  func decode(_ data: Data) throws -> DecodedDrawing {
    if data == Data("bad".utf8) { throw DrawingDecodeError("scripted failure") }
    return drawing
  }
}

func straightStroke(from a: Vec2, to b: Vec2, size: Double = 4, count: Int = 20, ink: ImportedInkKind = .pen) -> DecodedStroke {
  DecodedStroke(ink: ink, color: RGBA(1, 0, 0, 1), points: (0..<count).map { i in
    let t = Double(i) / Double(count - 1)
    return DecodedPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, width: size, height: size)
  })
}
