import Foundation
import CoreGraphics
import ImageIO
import InkCore

public struct ExportError: Error, Equatable, CustomStringConvertible {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var description: String { message }
}

/// Pages of a saved notebook out as files: one PNG per page, or all of them in one PDF. Every page is drawn by the engine's own renderer from the saved
/// package (paper, ruling, the PDF or scan under it, pictures, ink: what the screen shows), at `pixelsPerUnit` device pixels to a page unit, and a PDF page
/// holds that picture at the page's own size. The ink is therefore raster in the PDF (vector ink would need the stroke outlines as paths: not built); a
/// PDF page of the notebook is drawn into the picture at the same resolution, so it is raster too, with the ink on it.
///
/// Called off the main thread (it reads the package and waits for the GPU); the notebook must be saved first.
public final class PageExporter {
  public enum Format { case pdf, png }

  public static let defaultPixelsPerUnit = 2.5
  private let renderer: PagePreviewRenderer

  public init() throws { renderer = try PagePreviewRenderer() }

  /// The exported files in `directory`: `<name>.pdf`, or `<name>-<n>.png` per page, in the order of `pageIDs` (nil: every page of the notebook, in order).
  public func export(notebook url: URL, pageIDs: [PageID]? = nil, format: Format, name: String, into directory: URL, pixelsPerUnit: Double = PageExporter.defaultPixelsPerUnit) throws -> [URL] {
    let opened = try NotebookStorage.open(at: url, makePages: { [] })
    let wanted = pageIDs.map { ids in ids.compactMap { id in opened.pages.first { $0.id == id } } } ?? opened.pages
    guard !wanted.isEmpty else { throw ExportError("There is nothing to export.") }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let assets = DirectoryAssetStore(notebook: url)
    switch format {
    case .png:
      // One page at a time, each drawn, written and let go before the next (a 50-page export never holds more than one page's picture).
      return try wanted.enumerated().map { number, page in
        try autoreleasepool {
          let file = directory.appendingPathComponent("\(name)-\(number + 1).png")
          try picture(of: page, opened.storage, assets, pixelsPerUnit).write(to: file, options: .atomic)
          return file
        }
      }
    case .pdf:
      let file = directory.appendingPathComponent("\(name).pdf")
      guard let context = CGContext(file as CFURL, mediaBox: nil, nil) else { throw ExportError("Could not make the PDF.") }
      for page in wanted {
        try autoreleasepool {
          let png = try picture(of: page, opened.storage, assets, pixelsPerUnit)
          guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ExportError("A page could not be drawn.") }
          var box = CGRect(x: 0, y: 0, width: page.size.x, height: page.size.y)
          context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &box, length: MemoryLayout<CGRect>.size)] as CFDictionary)
          context.draw(image, in: box)
          context.endPDFPage()
        }
      }
      context.closePDF()
      return [file]
    }
  }

  private func picture(of page: Page, _ storage: NotebookStorage, _ assets: AssetStore, _ pixelsPerUnit: Double) throws -> Data {
    let width = max(Int((page.size.x * pixelsPerUnit).rounded()), 64)
    guard let png = renderer.previewPNG(page: page, storage: storage, assets: assets, width: width) else { throw ExportError("A page could not be drawn.") }
    return png
  }
}
