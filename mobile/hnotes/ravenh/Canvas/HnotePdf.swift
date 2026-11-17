import PDFKit
import UIKit

struct HnotePdfError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// The PDF halves of the Capacitor `HnoteCanvas` plugin (rasterizePdf /
/// exportPagesToPdf), as plain functions. Same behaviour, no bridge.
enum HnotePdf {
  /// One page of an export: its preview composite (or background, or blank).
  struct ExportPage {
    var preview: URL?
    var background: URL?
    /// An infinite note's content-bounding-box preview: cut into a grid of
    /// Letter pages (rows for a tall canvas, columns for a wide one), one PDF
    /// page each, instead of shrinking it to fit a single page.
    var tile: Bool = false
  }

  /// On-device PDF → per-page PNG rasterization (local-first import: no
  /// server round trip). Writes page-0001.png … page-NNNN.png into outputDir
  /// and returns them in order.
  static func rasterize(_ pdfUrl: URL, outputDir: URL, dpi: Double = CanvasConstants.pdfImportDpi) throws -> [URL] {
    guard let document = PDFDocument(url: pdfUrl) else {
      throw HnotePdfError(message: "Could not open PDF at \(pdfUrl.path)")
    }
    try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    var pagePaths: [URL] = []
    for index in 0..<document.pageCount {
      guard let page = document.page(at: index) else { continue }
      let mediaBox = page.bounds(for: .mediaBox)
      let scale = dpi / 72.0
      let size = CGSize(width: mediaBox.width * scale, height: mediaBox.height * scale)
      let image = page.thumbnail(of: size, for: .mediaBox)
      guard let png = image.pngData() else { throw HnotePdfError(message: "Failed to encode page \(index + 1)") }
      let fileUrl = outputDir.appendingPathComponent(String(format: "page-%04d.png", index + 1))
      try png.write(to: fileUrl, options: .atomic)
      pagePaths.append(fileUrl)
    }
    return pagePaths
  }

  /// Compose pages into a single US-Letter PDF at outputPath. Each page draws
  /// its preview composite (or background, or stays blank) aspect-fit; a
  /// `tile` page is cut into a grid of Letter tiles instead.
  static func exportPages(_ pages: [ExportPage], to outputUrl: URL) throws {
    let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
    let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
    try FileManager.default.createDirectory(at: outputUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
    try renderer.writePDF(to: outputUrl) { context in
      for page in pages {
        let source = page.preview ?? page.background
        guard let source,
          let data = try? Data(contentsOf: source),
          let image = UIImage(data: data), image.size.width > 0, image.size.height > 0
        else { context.beginPage(); continue } // blank page
        if page.tile {
          // The preview is the canvas's content bounding box. Fit its narrower
          // side to the page (a tall canvas fits the width and cuts into
          // Letter-height rows, a wide one fits the height and cuts into
          // Letter-width columns) and give every tile of the resulting grid its
          // own page, row-major. Each tile draws the whole image shifted so its
          // slice lands on the page; the media box clips the rest.
          let tall = image.size.height / image.size.width >= pageBounds.height / pageBounds.width
          let scale = tall ? pageBounds.width / image.size.width : pageBounds.height / image.size.height
          let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
          let columns = max(1, Int(ceil(drawSize.width / pageBounds.width - 0.001)))
          let rows = max(1, Int(ceil(drawSize.height / pageBounds.height - 0.001)))
          for row in 0..<rows {
            for column in 0..<columns {
              context.beginPage()
              image.draw(in: CGRect(
                x: -CGFloat(column) * pageBounds.width, y: -CGFloat(row) * pageBounds.height,
                width: drawSize.width, height: drawSize.height
              ))
            }
          }
          continue
        }
        context.beginPage()
        let scale = min(pageBounds.width / image.size.width, pageBounds.height / image.size.height)
        let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(
          x: (pageBounds.width - drawSize.width) / 2,
          y: (pageBounds.height - drawSize.height) / 2,
          width: drawSize.width,
          height: drawSize.height
        ))
      }
    }
  }

  /// file:// URL stripped of its ?v= cache-buster (port of files.ts rawPath).
  static func rawFileUrl(_ versioned: String?) -> URL? {
    guard let versioned, !versioned.isEmpty else { return nil }
    return URL(string: String(versioned.split(separator: "?", maxSplits: 1)[0]))
  }
}
