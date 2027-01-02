import Foundation
import InkCore

/// Draws a page of a saved notebook (its paper, ruling, PDF, images and ink, through the very renderer the screen uses) into a small PNG: the
/// library's covers and the page overview's thumbnails. It reads the notebook's package from disk (no live session needed: the notebook may be
/// closed), on the calling thread, so the app calls it from a background queue.
///
/// One `MetalContext` is built once and kept (compiling the shaders is the expensive part); a renderer is built per call, over throwaway stores
/// that read the page from the package. The pictures and the PDF's raster are decoded synchronously: the caller is already off the main thread
/// and wants the finished picture back.
public final class PagePreviewRenderer {
  private let context: MetalContext
  private let lock = NSLock()

  public init() throws { context = try MetalContext() }

  /// The PNG of page `index` of the notebook at `url` (-1: nothing; a notebook that cannot be read gives nil), `width` pixels wide.
  /// A page in a notebook is read from its file; `pageID` names it (the manifest's order is not trusted by a caller that may have
  /// reordered since saving).
  public func previewPNG(notebook url: URL, pageID: PageID? = nil, pageIndex: Int = 0, width: Int) -> Data? {
    guard let opened = try? NotebookStorage.open(at: url, makePages: { [] }) else { return nil }
    let pages = opened.pages
    let page = pageID.flatMap { id in pages.first { $0.id == id } } ?? (pages.indices.contains(pageIndex) ? pages[pageIndex] : nil)
    guard let page else { return nil }
    return previewPNG(page: page, storage: opened.storage, assets: DirectoryAssetStore(notebook: url), width: width)
  }

  public func previewPNG(page: Page, storage: NotebookStorage, assets: AssetStore, width: Int) -> Data? {
    previewImage(page: page, storage: storage, assets: assets, width: width).flatMap { PNGEncoder.encode($0) }
  }

  /// The page's pixels (BGRA, opaque) as the screen draws them, `width` pixels wide: what `previewPNG` encodes and what the page pictures
  /// (`PagePictureRenderer`) encode their own way.
  public func previewImage(page: Page, storage: NotebookStorage, assets: AssetStore, width: Int) -> NotebookRenderer.RenderedImage? {
    lock.lock(); defer { lock.unlock() }
    let queue = DispatchQueue(label: "ink.preview.apply")
    let strokes = StrokeStore(applyQueue: queue)
    let images = ImageStore(applyQueue: queue)
    strokes.attach(source: storage)
    images.attach(source: storage)
    strokes.ensureLoaded(page.id)
    images.ensureLoaded(page.id)
    guard let renderer = try? NotebookRenderer.contentRenderer(
      context: context, content: NotebookContent(strokes: strokes, images: images), pixels: AssetPixelSource(assets: assets),
      pdf: CGPDFPageRasterizer(assets: assets), synchronousImages: true, synchronousPDF: true) else { return nil }
    let layout = NotebookLayout(pages: [page])
    let scene = NotebookScene(pages: [page], layout: layout)
    let perUnit = Double(max(width, 8)) / page.size.x
    return renderer.renderRegion(scene: scene, page: page.id, rect: Rect(origin: .zero, size: page.size), pixelsPerUnit: perUnit)
  }

  /// The page of a saved notebook, by id, with the stores to draw it from (nil: the notebook cannot be read or has no such page).
  public func openPage(notebook url: URL, pageID: PageID) -> (page: Page, storage: NotebookStorage, assets: AssetStore)? {
    guard let opened = try? NotebookStorage.open(at: url, makePages: { [] }), let page = opened.pages.first(where: { $0.id == pageID }) else { return nil }
    return (page, opened.storage, DirectoryAssetStore(notebook: url))
  }
}
