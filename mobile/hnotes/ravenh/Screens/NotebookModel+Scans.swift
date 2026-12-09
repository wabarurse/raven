import Foundation
import UIKit

/// Importing scanned pages (the notebook toolbar's "+ scan"): each chosen scan
/// becomes a new page right after the current one, the scan as its background,
/// through the same repo path as a PDF page (`HnoteRepo.importPdf` →
/// `background.png` under the Blobs keys), so the pages sync and export like
/// PDF pages and can be written on. The scan stays in the pool. An infinite
/// notebook has one canvas and refuses pages: the scans are placed on it as
/// images through the image tool's path (`addImage`).
extension NotebookModel {
  /// The scans in the order given (the order the user selected them).
  func importScans(_ ids: [String]) async {
    let chosen = ids.compactMap { app.scans.store.item($0) }
    guard !chosen.isEmpty else { return }
    if infinite { await placeScansOnCanvas(chosen); return }
    try? await flushAll()
    let urls = chosen.map { app.scans.store.url(for: $0) }
    let outputDir = FileManager.default.temporaryDirectory.appendingPathComponent("hnote_\(hnoteId)_scan_import_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: outputDir) }
    let insertAt = pages.isEmpty ? 0 : min(activePageIndex + 1, pages.count)
    do {
      let files = try await Task.detached(priority: .userInitiated) { try ScanImport.pngFiles(urls, into: outputDir) }.value
      try app.repo.importPdf(hnoteId, pageImages: files, atPosition: insertAt)
      reloadPages()
      app.changed()
      jump(to: insertAt)
    } catch {
      NSLog("[ravenh] scan import failed: %@", error.localizedDescription)
      toast = "import failed — could not import these scans."
    }
  }

  private func placeScansOnCanvas(_ chosen: [ScanItem]) async {
    for (index, scan) in chosen.enumerated() {
      guard let data = try? Data(contentsOf: app.scans.store.url(for: scan)) else {
        toast = "add image failed — could not read this scan."
        return
      }
      await addImage(data: data, widthFraction: ScanImport.canvasWidthFraction, nudge: Double(index) * 0.04)
    }
  }
}

enum ScanImport {
  /// How wide a scan lands on an infinite canvas, in canvas widths.
  static let canvasWidthFraction = 0.8

  /// Writes each scan as scan-0001.png … into `directory`, in order — the
  /// per-page PNGs `HnoteRepo.importPdf` takes (what `HnotePdf.rasterize`
  /// produces for a PDF). Runs off the main thread.
  nonisolated static func pngFiles(_ scans: [URL], into directory: URL) throws -> [URL] {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var files: [URL] = []
    for (index, url) in scans.enumerated() {
      // One decoded page at a time: a batch of 2200 px scans must not pile up in memory.
      try autoreleasepool {
        guard let image = UIImage(contentsOfFile: url.path), let png = image.pngData() else {
          throw HnotePdfError(message: "Failed to read scan \(index + 1)")
        }
        let file = directory.appendingPathComponent(String(format: "scan-%04d.png", index + 1))
        try png.write(to: file, options: .atomic)
        files.append(file)
      }
    }
    return files
  }
}
