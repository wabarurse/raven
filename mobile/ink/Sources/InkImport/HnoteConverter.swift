import Foundation
import ImageIO
import InkCore
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A problem that did not stop the import but that the owner should know about.
public struct ImportWarning: Equatable, Codable {
  public var page: Int?
  public var message: String
  public init(page: Int?, message: String) { self.page = page; self.message = message }
}

/// The files of one page, as fetched (nil: the page has none, or the server answered 404).
public struct HnotePageBlobs {
  public var drawing: Data?
  public var background: Data?
  public var images: [String: Data]
  /// The page listed a drawing / background / picture the server did not have.
  public var missing: [String]

  public init(drawing: Data? = nil, background: Data? = nil, images: [String: Data] = [:], missing: [String] = []) {
    self.drawing = drawing; self.background = background; self.images = images; self.missing = missing
  }
}

/// One hnote with everything the converter needs, fetched.
public struct HnoteBundle {
  public var hnote: HnoteDTO
  public var blobs: [String: HnotePageBlobs]
  /// The pixel size of the first page's preview (PNG header), the best evidence of the width the notebook was written at.
  public var previewPixels: (width: Int, height: Int)?
  public var deviceShortSide: Double?

  public init(hnote: HnoteDTO, blobs: [String: HnotePageBlobs], previewPixels: (width: Int, height: Int)? = nil, deviceShortSide: Double? = nil) {
    self.hnote = hnote; self.blobs = blobs; self.previewPixels = previewPixels; self.deviceShortSide = deviceShortSide
  }
}

public struct ImportCounts: Codable, Equatable {
  public var pages = 0
  public var strokes = 0
  public var images = 0
  public var markerStrokes = 0
  public init() {}
}

public struct ConvertedPage {
  public var page: Page
  public var strokes: [Stroke]
  public var images: [ImageItem]
}

/// A drawing page whose file could not be read: kept as it is, so a later build can try again.
public struct UnreadDrawing {
  public var pageID: String
  public var data: Data
}

public struct ConvertedNotebook {
  public var pages: [ConvertedPage]
  public var newPageTemplate: PageTemplate
  public var warnings: [ImportWarning]
  public var counts: ImportCounts
  public var naturalWidth: Double
  public var widthSource: NaturalWidthSource
  public var unread: [UnreadDrawing]
  /// The ink and pictures of the notebook all lie on its pages.
  public var inkLength: Double
}

/// hnote → ravenink pages (pure but for the picture and background decoding of ImageIO): the one place the mapping of the plan lives. Strategy: the decoder.
public struct HnoteConverter {
  private let decoder: DrawingDecoder
  private let pageSideCap: Double

  public init(decoder: DrawingDecoder, pageSideCap: Double = ImportCalibration.maximumPageSide) {
    self.decoder = decoder
    self.pageSideCap = pageSideCap
  }

  public func convert(_ bundle: HnoteBundle, assets: AssetStore) throws -> ConvertedNotebook {
    let hnote = bundle.hnote
    let (naturalWidth, source) = NaturalWidthEstimator.estimate(previewPixels: bundle.previewPixels, deviceShortSide: bundle.deviceShortSide, isInfinite: hnote.isInfinite)
    let k = ImportCalibration.pageWidth / naturalWidth
    let strokeConverter = StrokeConverter(scale: k)
    var nextStroke: UInt64 = 1
    var warnings: [ImportWarning] = []
    var counts = ImportCounts()
    var unread: [UnreadDrawing] = []
    var pages: [ConvertedPage] = []
    var inkLength = 0.0
    var lastTemplate = PageTemplate.blankLight

    for (index, dto) in hnote.orderedPages.enumerated() {
      let blobs = bundle.blobs[dto.id] ?? HnotePageBlobs()
      let template = PageTemplate(string: dto.template)
      lastTemplate = template
      for what in blobs.missing { warnings.append(ImportWarning(page: index + 1, message: "the server has no \(what)")) }

      // 1. The ink, in drawing coordinates.
      var pending: [(nodes: [StrokeNode], color: InkColor, bounds: Rect, core: Rect)] = []
      if let data = blobs.drawing {
        do {
          let drawing = try decoder.decode(data)
          if drawing.emptyStrokes > 0 { warnings.append(ImportWarning(page: index + 1, message: "\(drawing.emptyStrokes) stroke(s) had no visible point")) }
          for stroke in drawing.strokes {
            let result = strokeConverter.nodes(of: stroke)
            if let why = result.dropped {
              warnings.append(ImportWarning(page: index + 1, message: "a stroke was left out (\(why.rawValue))"))
              continue
            }
            if stroke.ink == .marker { counts.markerStrokes += 1 }
            pending.append((result.nodes, strokeConverter.color(of: stroke), Self.bounds(of: result.nodes), Self.bounds(of: result.nodes, withRadius: false)))
          }
        } catch {
          warnings.append(ImportWarning(page: index + 1, message: "the page's drawing could not be read (\(error)); the page is empty, the file is kept"))
          unread.append(UnreadDrawing(pageID: dto.id, data: data))
        }
      }

      // 2. The pictures, in drawing coordinates.
      struct PendingImage { var id: String; var asset: AssetID; var pixels: (Int, Int); var center: Vec2; var width: Double; var angle: Double }
      var pendingImages: [PendingImage] = []
      for image in dto.images {
        guard let data = blobs.images[image.id] else { warnings.append(ImportWarning(page: index + 1, message: "a picture could not be fetched")); continue }
        guard let pixels = Self.pixelSize(of: data), let asset = try? assets.put(data) else {
          warnings.append(ImportWarning(page: index + 1, message: "a picture is not readable and was left out")); continue
        }
        let unit = ImportCalibration.pageWidth
        let boxW = image.width * unit
        let boxH = image.height * (hnote.isInfinite ? unit : ImportCalibration.pageSize.y)
        let boxX = image.x * unit, boxY = image.y * (hnote.isInfinite ? unit : ImportCalibration.pageSize.y)
        let aspect = Double(pixels.0) / Double(pixels.1)
        let width = min(boxW, boxH * aspect)
        guard width.isFinite, width > 0 else { continue }
        pendingImages.append(PendingImage(id: image.id, asset: asset, pixels: pixels, center: Vec2(boxX + boxW / 2, boxY + boxH / 2), width: width, angle: image.rotation))
      }

      // 3. The page(s) the content needs.
      // (A paged page keeps its Letter size when the pen's centre line is on it: a round cap past the edge was clipped there in ravenh too.)
      var content: Rect?, core: Rect?
      for s in pending {
        content = content.map { $0.union(s.bounds) } ?? s.bounds
        core = core.map { $0.union(s.core) } ?? s.core
      }
      for p in pendingImages {
        let item = ImageItem(id: ImageID(1), asset: p.asset, pixelWidth: p.pixels.0, pixelHeight: p.pixels.1, center: p.center, width: p.width, angle: p.angle)
        content = content.map { $0.union(item.bounds) } ?? item.bounds
        core = core.map { $0.union(item.bounds) } ?? item.bounds
      }
      let hasBackground = blobs.background != nil && !hnote.isInfinite
      let cap = hasBackground ? ImportCalibration.maximumBackgroundSide : pageSideCap
      var tiles = PageFitter.tiles(content: hnote.isInfinite ? content : core, infinite: hnote.isInfinite, cap: cap)
      if !hnote.isInfinite, tiles.first?.isLetter == false { tiles = PageFitter.tiles(content: content, infinite: false, cap: cap) }
      if hasBackground, tiles.count > 1 || (tiles.first?.size.x ?? 0) > ImportCalibration.maximumBackgroundSide || (tiles.first?.size.y ?? 0) > ImportCalibration.maximumBackgroundSide {
        // A raster page cannot be tiled or very large: the page stays Letter-sized at most the cap; the ink beyond stays in the file (clipped on screen).
        warnings.append(ImportWarning(page: index + 1, message: "ink lies far outside a page with a background; it is kept but may not show"))
        tiles = [PageTile(origin: .zero, size: ImportCalibration.pageSize, isLetter: true)]
      }

      for tile in tiles {
        let intersecting = tile.rect.insetBy(dx: -0.5, dy: -0.5)
        var strokes: [Stroke] = []
        for s in pending where tiles.count == 1 || s.bounds.intersects(intersecting) {
          let id = StrokeID(nextStroke)
          nextStroke += 1
          let nodes = s.nodes.map { StrokeNode(x: $0.x - Float(tile.origin.x), y: $0.y - Float(tile.origin.y), r: $0.r) }
          strokes.append(Stroke(id: id, color: s.color, nodes: nodes))
          inkLength += Self.length(of: nodes)
        }
        var items: [ImageItem] = []
        for p in pendingImages {
          let item = ImageItem(id: Self.imageID(hnote: hnote.id, image: p.id, tile: items.count + pages.count), asset: p.asset, pixelWidth: p.pixels.0, pixelHeight: p.pixels.1, center: p.center - tile.origin, width: p.width, angle: p.angle)
          if tiles.count == 1 || item.bounds.intersects(Rect(origin: .zero, size: tile.size)) { items.append(item) }
        }
        let page: Page
        if hasBackground, let png = blobs.background {
          let size = Vec2(tile.size.x.rounded(.up), tile.size.y.rounded(.up))
          do {
            let composed = try BackgroundComposer.compose(png: png, pageSize: size, letterOrigin: Vec2(-tile.origin.x, -tile.origin.y))
            let asset = try assets.put(composed.pdf)
            page = Page(size: size, background: .pdf(PDFPageRef(asset: asset, index: 0)))
          } catch {
            warnings.append(ImportWarning(page: index + 1, message: "the page's background could not be used (\(error)); the page keeps its template"))
            page = Self.templatePage(template, tile: tile)
          }
        } else {
          page = Self.templatePage(template, tile: tile)
        }
        counts.pages += 1
        counts.strokes += strokes.count
        counts.images += items.count
        pages.append(ConvertedPage(page: page, strokes: strokes, images: items))
      }
    }
    if pages.isEmpty { pages = [ConvertedPage(page: Page(background: .template(.blankLight)), strokes: [], images: [])]; counts.pages = 1 }
    return ConvertedNotebook(
      pages: pages, newPageTemplate: lastTemplate, warnings: warnings, counts: counts, naturalWidth: naturalWidth, widthSource: source, unread: unread, inkLength: inkLength)
  }

  // MARK: Pieces

  static func templatePage(_ template: PageTemplate, tile: PageTile) -> Page {
    if tile.isLetter { return Page(background: .template(template)) }
    // A grown or tiled page: the template's paper at the pitch of a Letter page, not of this wider one.
    return Page(size: tile.size, paper: template.paper(pageWidth: ImportCalibration.pageWidth))
  }

  static func bounds(of nodes: [StrokeNode], withRadius: Bool = true) -> Rect {
    var lo = Vec2(Double.infinity, Double.infinity), hi = Vec2(-Double.infinity, -Double.infinity)
    for n in nodes {
      let r = withRadius ? Double(n.r) : 0
      lo = Vec2(min(lo.x, Double(n.x) - r), min(lo.y, Double(n.y) - r))
      hi = Vec2(max(hi.x, Double(n.x) + r), max(hi.y, Double(n.y) + r))
    }
    return Rect(origin: lo, size: hi - lo)
  }

  static func length(of nodes: [StrokeNode]) -> Double {
    var total = 0.0
    for i in 1..<max(nodes.count, 1) { total += (nodes[i].point - nodes[i - 1].point).length }
    return total
  }

  static func pixelSize(of data: Data) -> (Int, Int)? {
    if let size = ImageHeader.pixelSize(of: data) { return (size.width, size.height) }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
    return (w, h)
  }

  /// A stable id for a picture (the same hnote image is always the same ImageID), never zero.
  static func imageID(hnote: String, image: String, tile: Int) -> ImageID {
    #if canImport(CryptoKit)
    let digest = SHA256.hash(data: Data("\(hnote)/\(image)/\(tile)".utf8))
    var raw: UInt64 = 0
    for byte in digest.prefix(8) { raw = raw << 8 | UInt64(byte) }
    return ImageID(raw == 0 ? 1 : raw)
    #else
    return ImageID(UInt64.random(in: 1...UInt64.max))
    #endif
  }
}

extension SIMD2 where Scalar == Double {
  var length: Double { (x * x + y * y).squareRoot() }
}
