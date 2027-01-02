#if canImport(UIKit)
import Foundation
import CoreGraphics
import CoreText
import ImageIO
import InkAsk
import InkCore
import InkRender

/// The pictures the agent asks for ("show me page 3", "give me an overview"): the pages of the notebook as it was when the ask was sent
/// (`pages`, so a number always means the same page, whatever he does meanwhile), drawn by the existing preview renderer (`PagePreviewRenderer`:
/// the screen's own shaders, paper, PDF, pictures and ink) from the notebook's open file after it has been saved.
///
/// Off the main thread, one page at a time (a picture is encoded and let go before the next page is drawn), so a 300-page notebook costs what the
/// pages asked for cost, at most 4 pictures of 2000 px or one contact sheet of 12 small tiles: never a picture per page.
final class NotebookPageImages: PageImageProvider {
  /// Brings the notebook's file up to date with what is on the screen (a stroke in progress included); returns when it is written.
  typealias Flush = @Sendable () async -> Void

  private let notebook: AskNotebook
  private let currentPage: @Sendable (PageID) -> Page?
  private let storage: NotebookStorage?
  private let assets: AssetStore
  private let flush: Flush
  private let previewer: PreviewerBox
  private let queue = DispatchQueue(label: "ink.ask.pages", qos: .userInitiated)

  /// One `PagePreviewRenderer` for the controller's life (compiling the shaders is its cost), made on first use.
  final class PreviewerBox: @unchecked Sendable {
    private var made: PagePreviewRenderer?
    private var failed = false
    func renderer() -> PagePreviewRenderer? {
      if let made { return made }
      if failed { return nil }
      made = try? PagePreviewRenderer()
      failed = made == nil
      return made
    }
  }

  init(notebook: AskNotebook, page: @escaping @Sendable (PageID) -> Page?, storage: NotebookStorage?, assets: AssetStore, previewer: PreviewerBox, flush: @escaping Flush) {
    self.notebook = notebook
    currentPage = page
    self.storage = storage
    self.assets = assets
    self.previewer = previewer
    self.flush = flush
  }

  struct Unavailable: Error {}

  /// The page as it is drawn now, found by the id the snapshot gives its number.
  private func pageToDraw(_ number: Int) -> Page {
    guard let id = notebook.page(number: number)?.id, let page = currentPage(id) else { return Page(size: Vec2(612, 792), background: .template(.blankDark)) }
    return page
  }

  func images(for need: PageNeed) async throws -> [PageImage] {
    guard storage != nil else { throw Unavailable() }
    let wanted = need.pages.filter { notebook.page(number: $0).flatMap { currentPage($0.id) } != nil }
    guard !wanted.isEmpty else { throw Unavailable() }
    await flush()
    switch need.kind {
    case .page:
      var out: [PageImage] = []
      for number in wanted {
        try Task.checkCancellation()
        out.append(try await pagePicture(number: number, width: need.width, maximumBytes: need.maximumPNGBytes))
      }
      return out
    case .overview:
      return [try await contactSheet(numbers: wanted, width: need.width, maximumBytes: need.maximumPNGBytes)]
    }
  }

  // MARK: One page

  private func pagePicture(number: Int, width: Int, maximumBytes: Int) async throws -> PageImage {
    let page = pageToDraw(number)
    let aspect = page.size.y / max(page.size.x, 1)
    let longSide = min(max(Int((aspect > 1 ? Double(width) * aspect : Double(width)).rounded()), 64), 2000)
    let png = try await AskPicture.fit(longSide: longSide, maximumBytes: maximumBytes) { [self] side in
      let pixelWidth = max(Int((aspect > 1 ? Double(side) / aspect : Double(side)).rounded()), 16)
      return try await onQueue { try self.render(page, width: pixelWidth) }
    }
    let size = PNGEncoder.size(ofPNG: png) ?? (width, Int(Double(width) * aspect))
    let free = await onQueue { self.freeAreas(of: page) }
    return PageImage(page: number, png: png, width: size.width, height: size.height, unitsWidth: notebook.page(number: number)?.size.x ?? page.size.x, unitsHeight: notebook.page(number: number)?.size.y ?? page.size.y, free: free)
  }

  private func render(_ page: Page, width: Int) throws -> Data {
    guard let storage, let renderer = previewer.renderer(), let png = autoreleasepool(invoking: { renderer.previewPNG(page: page, storage: storage, assets: assets, width: width) }) else { throw Unavailable() }
    return png
  }

  /// The page's emptiest areas from its saved ink and pictures (read from the file, off the main thread).
  private func freeAreas(of page: Page) -> [WireRect] {
    guard let storage else { return [] }
    var occupied = FreeSpaceFinder.occupiedRects(of: (try? storage.readStrokes(for: page.id)) ?? [])
    occupied += ((try? storage.readImages(for: page.id)) ?? []).map { $0.bounds }
    return FreeSpaceFinder.largestEmptyRects(pageSize: page.size, occupied: occupied).map { WireRect(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) }
  }

  // MARK: The overview

  private func contactSheet(numbers: [Int], width: Int, maximumBytes: Int) async throws -> PageImage {
    let first = pageToDraw(numbers[0])
    let layout = ContactSheetLayout(pages: numbers, aspect: first.size.y / max(first.size.x, 1), width: width)
    let png = try await AskPicture.fit(longSide: max(layout.width, layout.height), maximumBytes: maximumBytes) { [self] side in
      let scale = min(Double(side) / Double(max(layout.width, layout.height)), 1)
      return try await onQueue { try self.compose(layout, scale: scale) }
    }
    let size = PNGEncoder.size(ofPNG: png) ?? (layout.width, layout.height)
    return PageImage(page: 0, png: png, width: size.width, height: size.height, unitsWidth: first.size.x, unitsHeight: first.size.y)
  }

  /// The sheet: each page's own picture at tile size (decoded at that size only) under its number.
  private func compose(_ layout: ContactSheetLayout, scale: Double) throws -> Data {
    let width = max(Int((Double(layout.width) * scale).rounded()), 64), height = max(Int((Double(layout.height) * scale).rounded()), 64)
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { throw Unavailable() }
    context.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.22, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    func flipped(_ rect: Rect) -> CGRect { CGRect(x: rect.minX * scale, y: Double(height) - (rect.minY + rect.height) * scale, width: rect.width * scale, height: rect.height * scale) }
    for tile in layout.tiles {
      try autoreleasepool {
        let target = flipped(tile.picture)
        let pixelWidth = max(Int(target.width.rounded()), 16)
        let png = try render(pageToDraw(tile.page), width: pixelWidth)
        if let source = CGImageSourceCreateWithData(png as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(target.width, target.height).rounded(.up)] as CFDictionary) {
          context.draw(image, in: target)
        }
        let band = flipped(Rect(x: tile.frame.minX, y: tile.picture.maxY, width: tile.frame.width, height: tile.frame.height - tile.picture.height))
        draw(number: tile.page, in: band, into: context)
      }
    }
    guard let image = context.makeImage() else { throw Unavailable() }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { throw Unavailable() }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw Unavailable() }
    return out as Data
  }

  private func draw(number: Int, in band: CGRect, into context: CGContext) {
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, max(band.height * 0.7, 8), nil)
    let text = NSAttributedString(string: "\(number)", attributes: [.font: font, .foregroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1)])
    let line = CTLineCreateWithAttributedString(text)
    let bounds = CTLineGetBoundsWithOptions(line, [])
    context.textPosition = CGPoint(x: band.midX - bounds.width / 2, y: band.midY - bounds.height / 2 - bounds.minY)
    CTLineDraw(line, context)
  }

  // MARK: The queue

  private func onQueue<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try work() }) }
    }
  }

  private func onQueue<T>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume(returning: work()) }
    }
  }
}
#endif
