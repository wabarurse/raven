import ExpoModulesCore
import PDFKit

/// One page of a PDF export. Preview PNGs are full composites (background +
/// image layers + strokes, rendered by exportPreview on every autosave), so
/// the export draws those rather than re-implementing layer composition —
/// WYSIWYG by construction. Empty-string sentinels instead of String?; see
/// HnotePageRecord's doc comment on nullable @Fields breaking array bridging.
internal struct ExportPageRecord: Record {
  @Field var previewPath: String = ""
  @Field var backgroundPath: String = ""
}

public class TwozeroPencilkitModule: Module {
  public func definition() -> ModuleDefinition {
    Name("TwozeroPencilkit")

    View(TwozeroHnoteGroundView.self) {
      Events(
        "onDrawingChanged", "onActivePageChange", "onRequestCreatePage", "onPageLongPress",
        "onImageTransformChanged", "onSelectionScreenshot", "onImageDeleteRequested",
        "onRequestPenTool", "onPasteImage"
      )

      // Minimal per-page identity/state — see HnotePageRecord.swift.
      Prop("pages") { (view: TwozeroHnoteGroundView, pages: [HnotePageRecord]) in
        view.setPages(pages)
      }
      Prop("tool") { (view: TwozeroHnoteGroundView, tool: String) in
        view.setTool(tool)
      }
      Prop("color") { (view: TwozeroHnoteGroundView, hex: String) in
        view.setColor(hex)
      }
      Prop("strokeWidth") { (view: TwozeroHnoteGroundView, width: Double) in
        view.setStrokeWidth(width)
      }
      Prop("minZoom") { (view: TwozeroHnoteGroundView, value: Double) in
        view.minZoom = CGFloat(value)
      }
      Prop("maxZoom") { (view: TwozeroHnoteGroundView, value: Double) in
        view.maxZoom = CGFloat(value)
      }
      Prop("pageAspectRatio") { (view: TwozeroHnoteGroundView, value: Double) in
        view.pageAspectRatio = CGFloat(value)
      }
      Prop("pageMargin") { (view: TwozeroHnoteGroundView, value: Double) in
        view.pageMargin = CGFloat(value)
      }
      Prop("pageGap") { (view: TwozeroHnoteGroundView, value: Double) in
        view.pageGap = CGFloat(value)
      }

      // Page-keyed async functions — RN always passes which page it means,
      // since Ground hosts the whole document, not just one canvas.
      AsyncFunction("exportDrawing") { (view: TwozeroHnoteGroundView, pageId: String, promise: Promise) in
        view.exportDrawing(pageId: pageId, promise: promise)
      }
      AsyncFunction("exportPreview") { (view: TwozeroHnoteGroundView, pageId: String, scale: Double, promise: Promise) in
        view.exportPreview(pageId: pageId, scale: scale, promise: promise)
      }
      AsyncFunction("loadDrawing") { (view: TwozeroHnoteGroundView, pageId: String, base64: String, promise: Promise) in
        view.loadDrawing(pageId: pageId, base64: base64, promise: promise)
      }
      AsyncFunction("undo") { (view: TwozeroHnoteGroundView, pageId: String, promise: Promise) in
        view.undo(pageId: pageId, promise: promise)
      }
      AsyncFunction("redo") { (view: TwozeroHnoteGroundView, pageId: String, promise: Promise) in
        view.redo(pageId: pageId, promise: promise)
      }
      AsyncFunction("scrollToPage") { (view: TwozeroHnoteGroundView, index: Int, animated: Bool, promise: Promise) in
        view.scrollToPage(index: index, animated: animated, promise: promise)
      }

      // File-based drawing I/O — local-first blobs live on this device, so
      // skip base64 bridging and read/write the files natively.
      AsyncFunction("loadDrawingFromFile") { (view: TwozeroHnoteGroundView, pageId: String, path: String, promise: Promise) in
        view.loadDrawingFromFile(pageId: pageId, path: path, promise: promise)
      }
      AsyncFunction("exportDrawingToFile") { (view: TwozeroHnoteGroundView, pageId: String, path: String, promise: Promise) in
        view.exportDrawingToFile(pageId: pageId, path: path, promise: promise)
      }
      AsyncFunction("exportPreviewToFile") { (view: TwozeroHnoteGroundView, pageId: String, scale: Double, path: String, promise: Promise) in
        view.exportPreviewToFile(pageId: pageId, scale: scale, path: path, promise: promise)
      }
    }

    // On-device PDF → per-page PNG rasterization (local-first import: no
    // server round trip). Writes page-0001.png … page-NNNN.png into outputDir.
    AsyncFunction("rasterizePdf") { (pdfPath: String, outputDir: String, dpi: Double, promise: Promise) in
      DispatchQueue.global(qos: .userInitiated).async {
        let pdfUrl = BlobLoader.fileURL(fromPathOrUri: pdfPath)
        guard let document = PDFDocument(url: pdfUrl) else {
          promise.reject("ERR_PDF_OPEN", "Could not open PDF at \(pdfUrl.path)")
          return
        }
        let outUrl = BlobLoader.fileURL(fromPathOrUri: outputDir)
        do {
          try FileManager.default.createDirectory(at: outUrl, withIntermediateDirectories: true)
        } catch {
          promise.reject("ERR_MKDIR", error.localizedDescription)
          return
        }
        var pagePaths: [String] = []
        for index in 0..<document.pageCount {
          guard let page = document.page(at: index) else { continue }
          let mediaBox = page.bounds(for: .mediaBox)
          let scale = dpi / 72.0
          let size = CGSize(width: mediaBox.width * scale, height: mediaBox.height * scale)
          let image = page.thumbnail(of: size, for: .mediaBox)
          guard let png = image.pngData() else {
            promise.reject("ERR_PNG", "Failed to encode page \(index + 1)")
            return
          }
          let fileUrl = outUrl.appendingPathComponent(String(format: "page-%04d.png", index + 1))
          do {
            try png.write(to: fileUrl, options: .atomic)
          } catch {
            promise.reject("ERR_WRITE", error.localizedDescription)
            return
          }
          pagePaths.append(fileUrl.absoluteString)
        }
        promise.resolve(["pageCount": document.pageCount, "pagePaths": pagePaths])
      }
    }

    // Compose pages into a single US-Letter PDF at outputPath. Each page
    // draws its preview composite (or background, or stays blank) aspect-fit.
    AsyncFunction("exportPagesToPdf") { (pages: [ExportPageRecord], outputPath: String, promise: Promise) in
      DispatchQueue.global(qos: .userInitiated).async {
        let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let outUrl = BlobLoader.fileURL(fromPathOrUri: outputPath)
        let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
        do {
          try renderer.writePDF(to: outUrl) { context in
            for page in pages {
              context.beginPage()
              let source = page.previewPath.isEmpty ? page.backgroundPath : page.previewPath
              guard !source.isEmpty,
                let data = try? Data(contentsOf: BlobLoader.fileURL(fromPathOrUri: source)),
                let image = UIImage(data: data), image.size.width > 0, image.size.height > 0
              else { continue } // blank page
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
          promise.resolve(outUrl.absoluteString)
        } catch {
          promise.reject("ERR_PDF_EXPORT", error.localizedDescription)
        }
      }
    }
  }
}
