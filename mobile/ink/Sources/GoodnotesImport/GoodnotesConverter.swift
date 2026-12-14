import CoreGraphics
import Foundation
import GoodnotesDecoder
import InkCore

/// A notebook ready to be written: pages, their content, and the files (PDFs and pictures) the pages refer to.
public struct ConvertedNotebook {
  public var title: String
  public var pages: [Page]
  public var content: [PageID: NotebookStorage.PageSnapshot]
  public var assets: [AssetID: Data]
  public var pageReports: [ConvertedPageReport]
}

public struct ConvertedPageReport: Equatable {
  public var pageNumber: Int
  public var goodnotesSize: Vec2
  public var size: Vec2
  public var scale: Double
  public var strokes: Int
  public var images: Int
  /// The PDF paper, as "asset#index", or "plain paper".
  public var background: String
  public var notes: [String]
}

/// Turns a decoded Goodnotes document into a ravenink notebook. Pure: reads the model, writes nothing (`NotebookWriter` writes).
///
/// Paper: a page drawn on a PDF (the Goodnotes template papers are PDFs) becomes a ravenink PDF page of the same file; its size is the PDF page's size in points and
/// the page's ink is scaled by (that width / the Goodnotes page width), so ink and paper stay one. A page with plain paper becomes a custom paper of its colour.
public struct GoodnotesConverter {
  public let options: ConversionOptions
  public let converters: [ContentConverter]

  public init(options: ConversionOptions = ConversionOptions(), converters: [ContentConverter] = [StrokeConverter(), LineConverter(), ImageConverter()]) {
    self.options = options
    self.converters = converters
  }

  public func convert(_ document: GNDocument) throws -> ConvertedNotebook {
    let mint = IdentityMint()
    var assets: [AssetID: Data] = [:]
    var pdfAssets: [UUID: AssetID] = [:]
    for (id, attachment) in document.attachments {
      let asset = AssetHash.id(of: attachment.data)
      assets[asset] = attachment.data
      pdfAssets[id] = asset
    }
    var pages: [Page] = []
    var content: [PageID: NotebookStorage.PageSnapshot] = [:]
    var reports: [ConvertedPageReport] = []
    for (number, gn) in document.pages.enumerated() {
      var notes: [String] = []
      let (page, geometry, label) = try makePage(gn, attachments: document.attachments, pdfAssets: pdfAssets, notes: &notes)
      var made = ConvertedPageContent()
      for item in gn.items {
        guard let converter = converters.first(where: { $0.handles(item.content) }) else {
          made.notes.append("no converter for an item: skipped")
          continue
        }
        converter.convert(item.content, geometry: geometry, mint: mint, into: &made)
      }
      assets.merge(made.assets) { first, _ in first }
      pages.append(page)
      if !made.strokes.isEmpty || !made.images.isEmpty { content[page.id] = NotebookStorage.PageSnapshot(strokes: made.strokes, images: made.images) }
      reports.append(ConvertedPageReport(pageNumber: number + 1, goodnotesSize: Vec2(gn.size.x, gn.size.y), size: page.size, scale: geometry.scale,
                                         strokes: made.strokes.count, images: made.images.count, background: label, notes: notes + made.notes))
    }
    return ConvertedNotebook(title: document.title, pages: pages, content: content, assets: assets, pageReports: reports)
  }

  private func makePage(_ gn: GNPage, attachments: [UUID: GNAttachment], pdfAssets: [UUID: AssetID], notes: inout [String]) throws -> (Page, PageGeometry, String) {
    switch gn.background {
    case .pdf(let attachmentID, let index):
      guard let asset = pdfAssets[attachmentID], let file = attachments[attachmentID]?.data else { throw GoodnotesReader.Failure.missingAttachment(attachmentID.uuidString) }
      var size = fitted(gn.size)
      var scale = options.scaling == .keepUnits ? 1 : size.x / gn.size.x
      if let box = Self.pdfPageSize(file, index: index) {
        if options.scaling == .pointUnits {
          size = box
          scale = box.x / gn.size.x
          let aspectError = abs((gn.size.y * scale) / box.y - 1)
          if aspectError > 0.01 { notes.append(String(format: "the paper's proportion differs from the page's by %.1f%%: the paper is drawn stretched to the page, as ravenink does for every PDF page", aspectError * 100)) }
        }
      } else {
        notes.append("the paper PDF could not be measured; the page keeps the Goodnotes proportion")
      }
      if options.scaling == .keepUnits { size = Vec2(gn.size.x, gn.size.y) }
      let page = Page(size: size, background: .pdf(PDFPageRef(asset: asset, index: index)))
      return (page, PageGeometry(scale: scale, size: size), "PDF \(asset)#\(index)")
    case .plain(let color):
      let size = options.scaling == .keepUnits ? Vec2(gn.size.x, gn.size.y) : fitted(gn.size)
      let scale = options.scaling == .keepUnits ? 1 : size.x / gn.size.x
      let paper = PaperSpec(fill: RGBA(Double(color.r), Double(color.g), Double(color.b), Double(color.a)), ruling: .none)
      return (Page(size: size, paper: paper), PageGeometry(scale: scale, size: size), "plain paper")
    }
  }

  /// The Goodnotes page scaled so it is `plainPageWidth` wide.
  private func fitted(_ size: GNPoint) -> Vec2 {
    let s = options.plainPageWidth / size.x
    return Vec2(size.x * s, size.y * s)
  }

  /// A PDF page's size as ravenink's own PDF import measures it (crop box, rotation, size range).
  static func pdfPageSize(_ data: Data, index: Int) -> Vec2? {
    guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), index + 1 <= pdf.numberOfPages, let page = pdf.page(at: index + 1) else { return nil }
    let box = page.getBoxRect(.cropBox)
    return PDFPageSizing.pageSize(boxWidth: Double(box.width), boxHeight: Double(box.height), rotation: Int(page.rotationAngle))
  }
}
