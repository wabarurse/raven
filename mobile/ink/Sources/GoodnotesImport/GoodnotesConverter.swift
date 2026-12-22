import CoreGraphics
import Foundation
import GoodnotesDecoder
import InkCore
import InkLibrary

/// A notebook ready to be written: pages, their content, and the files (PDFs and pictures) the pages refer to.
public struct ConvertedNotebook {
  /// The notebook's id, derived from the Goodnotes document's (`DeterministicID`): the same for every import of the document.
  public var id: UUID
  /// The document's own times (its earliest and latest edit), kept so a re-import carries the same ones.
  public var createdAt: Date?
  public var modifiedAt: Date?
  /// "light" when the first page is a PDF page (a library's placeholder for the cover), as the app works it out.
  public var coverTone: String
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

  public init(options: ConversionOptions = ConversionOptions(), converters: [ContentConverter] = [StrokeConverter(), LineConverter(), PolylineConverter(), EllipseConverter(), ImageConverter()]) {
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
      let (page, geometry, label) = try makePage(gn, id: DeterministicID.page(goodnotesID: gn.id), attachments: document.attachments, pdfAssets: pdfAssets, notes: &notes)
      var made = ConvertedPageContent()
      mint.begin(page: page.id)
      for item in gn.items {
        guard let converter = converters.first(where: { $0.handles(item.content) }) else {
          made.notes.append("no converter for an item: skipped")
          continue
        }
        converter.convert(item.content, geometry: geometry, mint: mint, into: &made)
      }
      if let note = Self.inkUnderPictures(gn) { made.notes.append(note) }
      assets.merge(made.assets) { first, _ in first }
      pages.append(page)
      if !made.strokes.isEmpty || !made.images.isEmpty { content[page.id] = NotebookStorage.PageSnapshot(strokes: made.strokes, images: made.images) }
      reports.append(ConvertedPageReport(pageNumber: number + 1, goodnotesSize: Vec2(gn.size.x, gn.size.y), size: page.size, scale: geometry.scale,
                                         strokes: made.strokes.count, images: made.images.count, background: label, notes: notes + made.notes))
    }
    let id = document.id.map(DeterministicID.notebook(documentID:)) ?? DeterministicID.notebook(pageIDs: document.pages.map { $0.id })
    let tone = pages.first.map { CoverTone(page: $0).rawValue } ?? "dark"
    return ConvertedNotebook(id: id, createdAt: document.createdAt, modifiedAt: document.modifiedAt, coverTone: tone, title: options.title ?? document.title, pages: pages, content: content, assets: assets, pageReports: reports)
  }

  private func makePage(_ gn: GNPage, id: PageID, attachments: [UUID: GNAttachment], pdfAssets: [UUID: AssetID], notes: inout [String]) throws -> (Page, PageGeometry, String) {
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
      let page = Page(id: id, size: size, background: .pdf(PDFPageRef(asset: asset, index: index)))
      return (page, PageGeometry(scale: scale, size: size), "PDF \(asset)#\(index)")
    case .plain(let color):
      let size = options.scaling == .keepUnits ? Vec2(gn.size.x, gn.size.y) : fitted(gn.size)
      let scale = options.scaling == .keepUnits ? 1 : size.x / gn.size.x
      let paper = PaperSpec(fill: RGBA(Double(color.r), Double(color.g), Double(color.b), Double(color.a)), ruling: .none)
      return (Page(id: id, size: size, paper: paper), PageGeometry(scale: scale, size: size), "plain paper")
    }
  }

  /// Ravenink draws every picture under the ink; a stroke that Goodnotes had under a picture (a lower z, a node inside the picture's frame) comes out on top of
  /// it. Nil when there is none (the owner's cs348 pictures have every stroke over them above them).
  static func inkUnderPictures(_ page: GNPage) -> String? {
    var covered = 0
    for item in page.items {
      guard case .image(let image) = item.content else { continue }
      let x0 = image.center.x - image.size.x / 2, x1 = image.center.x + image.size.x / 2
      let y0 = image.center.y - image.size.y / 2, y1 = image.center.y + image.size.y / 2
      for other in page.items where other.z < item.z {
        guard case .stroke(let stroke) = other.content else { continue }
        let nodes = [stroke.start] + stroke.segments.flatMap { [$0.control, $0.end] }
        if nodes.contains(where: { Double($0.x) > x0 && Double($0.x) < x1 && Double($0.y) > y0 && Double($0.y) < y1 }) { covered += 1 }
      }
    }
    return covered == 0 ? nil : "\(covered) stroke\(covered == 1 ? " was" : "s were") under a picture in Goodnotes; ravenink draws pictures under the ink, so they now show on top of it"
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
