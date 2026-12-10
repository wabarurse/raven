import Foundation
import CoreGraphics
import InkCore

/// Why a PDF could not be used.
public enum PDFFailure: Error, Equatable, CustomStringConvertible {
  /// Not a PDF, or one CoreGraphics cannot read.
  case unreadable
  /// It needs a password (an owner-password-only PDF opens without one and is accepted).
  case encrypted
  case empty
  case pageMissing(Int)
  case tooLarge

  public var description: String {
    switch self {
    case .unreadable: return "the file is not a PDF that can be read"
    case .encrypted: return "this PDF is password protected, and ravenink cannot open it"
    case .empty: return "this PDF has no pages"
    case .pageMissing(let index): return "the PDF has no page \(index + 1)"
    case .tooLarge: return "the PDF page is too large to draw"
    }
  }
}

/// One raster of one PDF page: `region` (page units, y down, in the page's own size) drawn into `pixelWidth` x `pixelHeight` pixels.
public struct PDFRasterJob: Equatable {
  public let page: PDFPageRef
  /// The page's size in the notebook (what the PDF page is scaled to fill).
  public let pageSize: Vec2
  public let region: Rect
  public let pixelWidth: Int
  public let pixelHeight: Int

  public init(page: PDFPageRef, pageSize: Vec2, region: Rect, pixelWidth: Int, pixelHeight: Int) {
    self.page = page
    self.pageSize = pageSize
    self.region = region
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
  }
}

/// Where the renderer gets the pixels of a PDF page, at the size and place it asks for. Called on a raster queue, never on the main
/// thread, from up to two threads at once; a source may be slow. The app's reads the notebook's PDF files with CoreGraphics; a test's
/// makes pixels from a formula.
public protocol PDFPageRasterizer: AnyObject {
  /// Opaque premultiplied BGRA sRGB, rows from the top, on white.
  func rasterize(_ job: PDFRasterJob) throws -> DecodedImage
}

/// What import makes of a PDF file before it is stored: the bytes as they are, and the size of every page.
public struct ImportedPDF {
  public let data: Data
  public let pages: [PDFPageInfo]
}

enum PDFDocumentOpener {
  /// Opens the PDF and unlocks one whose password is empty (owner-password-only protection); a PDF that needs a password is refused.
  static func open(_ data: Data) throws -> CGPDFDocument {
    guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { throw PDFFailure.unreadable }
    if document.isEncrypted && !document.isUnlocked && !document.unlockWithPassword("") { throw PDFFailure.encrypted }
    guard document.isUnlocked else { throw PDFFailure.encrypted }
    guard document.numberOfPages > 0 else { throw PDFFailure.empty }
    return document
  }

  /// A page's size in the notebook: the crop box with the page's rotation applied, within `PDFPageSizing.longerSideRange`.
  static func info(of page: CGPDFPage) -> PDFPageInfo {
    let box = page.getBoxRect(.cropBox)
    return PDFPageInfo(size: PDFPageSizing.pageSize(boxWidth: Double(box.width), boxHeight: Double(box.height), rotation: Int(page.rotationAngle)))
  }
}

/// Import of a PDF: read once, off the main thread, to learn the page count and every page's size. Nothing is rasterised: a 200-page PDF costs
/// 200 box lookups.
public enum PDFImporter {
  public static func prepare(_ data: Data) throws -> ImportedPDF {
    let document = try PDFDocumentOpener.open(data)
    var pages: [PDFPageInfo] = []
    pages.reserveCapacity(document.numberOfPages)
    for number in 1...document.numberOfPages {
      guard let page = document.page(at: number) else { throw PDFFailure.pageMissing(number - 1) }
      pages.append(PDFDocumentOpener.info(of: page))
    }
    return ImportedPDF(data: data, pages: pages)
  }
}

/// A notebook's open PDF documents: each file is opened once and kept open, with up to two instances (one per raster thread: a
/// `CGPDFDocument` is drawn from one thread at a time), so a tile raster never pays to parse the file again.
final class PDFDocumentPool {
  static let maximumInstances = 2
  private let data: Data
  private let condition = NSCondition()
  private var free: [CGPDFDocument] = []
  private var created = 0

  init(data: Data) throws {
    self.data = data
    free = [try PDFDocumentOpener.open(data)]
    created = 1
  }

  func withDocument<T>(_ body: (CGPDFDocument) throws -> T) throws -> T {
    let document = try lease()
    defer { giveBack(document) }
    return try body(document)
  }

  private func lease() throws -> CGPDFDocument {
    condition.lock()
    while free.isEmpty && created >= Self.maximumInstances { condition.wait() }
    if let document = free.popLast() {
      condition.unlock()
      return document
    }
    created += 1
    condition.unlock()
    do {
      return try PDFDocumentOpener.open(data)
    } catch {
      condition.lock()
      created -= 1
      condition.signal()
      condition.unlock()
      throw error
    }
  }

  private func giveBack(_ document: CGPDFDocument) {
    condition.lock()
    free.append(document)
    condition.signal()
    condition.unlock()
  }
}

/// Rasterises the PDF files of an `AssetStore` with CoreGraphics (`CGPDFDocument`, no PDFKit view): the page is drawn through its crop box
/// and rotation into a bitmap that holds just the asked region, on white, clipped to the page, with the CTM that puts the region's corner
/// at the bitmap's. The file is read from the store (and hashed) once per notebook open and kept open in a `PDFDocumentPool`.
public final class CGPDFPageRasterizer: PDFPageRasterizer {
  private let assets: AssetStore
  private let lock = NSLock()
  private var pools: [AssetID: PDFDocumentPool] = [:]

  public init(assets: AssetStore) { self.assets = assets }

  public func rasterize(_ job: PDFRasterJob) throws -> DecodedImage {
    let pool = try self.pool(for: job.page.asset)
    return try pool.withDocument { try Self.draw($0, job) }
  }

  /// The open documents of `asset`. The file is read, hashed and parsed OUTSIDE the lock (a 50 MB scan takes a while, and the other raster
  /// thread may want a PDF that is already open); two threads opening the same file at once keep the first pool made.
  private func pool(for asset: AssetID) throws -> PDFDocumentPool {
    lock.lock()
    if let pool = pools[asset] { lock.unlock(); return pool }
    lock.unlock()
    let made: PDFDocumentPool
    do { made = try PDFDocumentPool(data: try assets.data(for: asset)) } catch let failure as PDFFailure { throw failure } catch { throw PDFFailure.unreadable }
    lock.lock(); defer { lock.unlock() }
    if let pool = pools[asset] { return pool }
    pools[asset] = made
    return made
  }

  /// Draws `job.region` of the page into new pixels. Static and pure in its inputs, so the tests can call it with a document of their own.
  static func draw(_ document: CGPDFDocument, _ job: PDFRasterJob) throws -> DecodedImage {
    guard let page = document.page(at: job.page.index + 1) else { throw PDFFailure.pageMissing(job.page.index) }
    let width = job.pixelWidth, height = job.pixelHeight
    guard width > 0, height > 0, width <= 8192, height <= 8192, job.region.width > 0, job.region.height > 0 else { throw PDFFailure.tooLarge }
    var bytes = [UInt8](repeating: 255, count: width * height * 4)   // white, opaque
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
      guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return false }
      context.interpolationQuality = .high
      context.setAllowsAntialiasing(true)
      context.setShouldAntialias(true)
      let pageRect = CGRect(x: 0, y: 0, width: job.pageSize.x, height: job.pageSize.y)
      // Bitmap pixels from the region (page units, y down) ...
      context.scaleBy(x: Double(width) / job.region.width, y: Double(height) / job.region.height)
      context.translateBy(x: -job.region.minX, y: -(job.pageSize.y - job.region.maxY))
      // ... the page as a y-up rectangle of its size in the notebook, the PDF page (crop box, own rotation) filling it ...
      context.clip(to: pageRect)
      // `getDrawingTransform` scales a box DOWN into the rectangle but never up: a page smaller than the size range (a 100-point
      // label made 200 units) would sit at its own size in the middle of a white page. So the transform maps the crop box (turned)
      // onto a rectangle of its own size, and a plain scale takes that onto the page's size in the notebook.
      let box = page.getBoxRect(.cropBox)
      let quarter = ((Int(page.rotationAngle) % 360) + 360) % 180 == 90
      let natural = CGRect(x: 0, y: 0, width: quarter ? box.height : box.width, height: quarter ? box.width : box.height)
      if natural.width > 0, natural.height > 0 { context.scaleBy(x: pageRect.width / natural.width, y: pageRect.height / natural.height) }
      context.concatenate(page.getDrawingTransform(.cropBox, rect: natural, rotate: 0, preserveAspectRatio: true))
      context.drawPDFPage(page)
      return true
    }
    guard drawn else { throw PDFFailure.unreadable }
    return DecodedImage(width: width, height: height, bgra: bytes)
  }
}
