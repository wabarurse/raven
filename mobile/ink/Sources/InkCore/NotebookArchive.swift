import Foundation

/// The notebook on disk: pages and their strokes in page units, nothing else (no zoom, no camera).
///
/// Generation 1 of the notebook file (one file, read and written whole; generation 2, a directory with a file per
/// page, is `NotebookPackage`, and `NotebookFile.load` reads both).
///
/// Format "RINK", version 4, little-endian, column-oriented:
///
///     "RINK"  u16 version  u16 flags(0)  u32 pageCount
///     v3+ (and the templates' v2): string newPageTemplate   (varint byte count, utf8: ravenh's template string, e.g. "grid-dark";
///                                        the template pages added next get)
///     pageCount x ( u32 length  payload[length] )
///     u32 CRC-32 of every byte before it
///
///     page payload: uuid[16]  f64 width  f64 height
///                   paper: rgba8 fill, u8 ruling (0 none, 1 grid, 2 lined; 2 is payload version 2 only),
///                          grid or lined: f64 spacing, f64 lineWidth, rgba8
///                   payload version 2: u8 hasTemplate, then if 1: string template (the page's template, ravenh's string)
///                   payload version 3 (ink step 7): u8 background kind, 0 = none of the below (the paper above is the page's, a custom one), 1 = a
///                     template, then string template (as in version 2), 2 = a PDF page, then 32 bytes asset (the SHA-256 of the PDF file in the
///                     notebook's assets directory) and varint page index. A page of kind 2 has the white paper above; its size is the PDF page's.
///                   varint strokeCount
///                   then, when strokeCount > 0, whole columns across the page's strokes:
///                     ids          zigzag varint, difference from the previous id
///                     colours      u32 packed rgba x strokeCount
///                     nodeCounts   varint x strokeCount
///                     x, y, r      f32 x totalNodes each (the nodes of all strokes, in order)
///                   then optional extensions, each a u8 tag and its data; a reader stops at a tag it does not know:
///                     tag 1, union groups (ink step 4 follow-up): varint k, then k x (varint index delta from the previous
///                       entry's stroke, zigzag varint group id minus the stroke's id) for the strokes whose group is not
///                       their own id (the pieces the eraser cut from one stroke). Readers before it skip these bytes.
///                     tag 2, images (ink step 6): varint k, then k x (u64 id, 32 bytes asset (SHA-256 of the image file in the notebook's
///                       assets directory), varint pixel width, varint pixel height, f64 centre x, f64 centre y, f64 width, f64 angle), bottom
///                       image first. A reader that does not know the tag stops there and reads the page as it was before images.
///                     tag 3, image crops (ink step 6, the crop feature): varint k, then k x (u64 image id, f64 x0, f64 y0, f64 x1, f64 y1) for the
///                       images of tag 2 that show only part of their picture (fractions of the whole picture, from its top-left corner; the
///                       image's width above is the width of the part that shows). A file without the tag has no crop anywhere (every file
///                       before the feature), and a reader before it stops at the tag and shows whole pictures.
///                   (bytes after what this version knows are skipped: the length frames the payload)
///
/// Columns keep like values together (a later version can delta- or quantise-code a column
/// without touching the rest) and the per-page frames let a reader load pages lazily, which step 2
/// does not need yet (it loads them all). Floats are written bit for bit, so a round trip is exact.
/// Versions: a file with a higher version than `currentVersion` is refused with `.unsupportedVersion`,
/// never half read; a lower one is read by the code for its version.
///
/// Version history (two changes both numbered 2 in their own PRs, merged into 3):
///   1. the first format: papers only (blank dark, grid dark), no template strings; tag 1 groups from ink step 4.
///   2. "templates" (step 1's owner feedback, PRs 2-5): the new-page template string in the header, per page the template
///      string (payload version 2), the lined ruling. No images.
///   2'. "images" (ink step 6's own, before this merge): payload version 1 plus the images extension (tag 2). No templates.
///   3. both: header string, payload version 2, extensions 1 and 2.
///   4. PDF pages (ink step 7): payload version 3 (the background kind byte, with the PDF page reference). What this build writes.
/// Versions 2 and 2' are told apart by the byte after the page count: the templates' header string (a canonical ravenh
/// string, which the first bytes of 2''s first page length never form) or not. A version 1 file's pages whose paper is exactly a
/// template's (blank dark, grid dark at its own width: all it ever wrote) come back as that template, any other paper as a
/// custom paper as stored; a file without the header string leaves the document's new-page template as it is.
///
/// The page payload has its own version (`pagePayloadVersion`; 1: no template block, 2: with it, 3: with the background kind) because the notebook directory
/// (`NotebookPackage`) embeds the same payload under its own version numbers.
public enum NotebookArchive {
  /// Single-file version 3 = the page templates AND the images (see the history above).
  public static let versionTemplatesAndImages = 3
  /// Single-file version 4 = PDF pages (ink step 7). The next change takes 5.
  public static let versionPdfBackgrounds = 4
  public static let currentVersion = versionPdfBackgrounds
  /// The version of what `encodePage` writes.
  public static let pagePayloadVersion = 3

  /// The page payload version a single file of `version` holds (`templates`: for version 2, whether it is the templates' layout).
  static func pagePayloadVersion(ofArchive version: Int, templates: Bool) -> Int {
    if version >= versionPdfBackgrounds { return 3 }
    return templates ? 2 : 1
  }
  static let magic = Data("RINK".utf8)

  public enum Failure: Error, Equatable, CustomStringConvertible {
    case badMagic
    case unsupportedVersion(Int)
    case truncated
    case checksumMismatch
    case corrupt(String)

    public var description: String {
      switch self {
      case .badMagic: return "not an ink notebook file"
      case .unsupportedVersion(let v): return "notebook file version \(v) is newer than this app reads"   // (the single file and the package count versions apart)
      case .truncated: return "the notebook file is cut short"
      case .checksumMismatch: return "the notebook file is damaged (checksum)"
      case .corrupt(let why): return "the notebook file is damaged (\(why))"
      }
    }
  }

  /// What a file holds.
  public struct Contents: Equatable {
    public var pages: [Page]
    public var strokes: [PageID: [Stroke]]
    public var images: [PageID: [ImageItem]]
    /// The template pages added next get; nil for a file that stored none (version 1, the images-only 2').
    public var newPageTemplate: PageTemplate?

    public init(pages: [Page], strokes: [PageID: [Stroke]], images: [PageID: [ImageItem]] = [:], newPageTemplate: PageTemplate? = nil) {
      self.pages = pages
      self.strokes = strokes
      self.images = images
      self.newPageTemplate = newPageTemplate
    }
  }

  // MARK: Encode

  public static func encode(document: Document, strokes: StrokeStore, images: ImageStore? = nil) -> Data {
    encode(pages: document.pages, strokes: strokes, images: images, newPageTemplate: document.newPageTemplate)
  }

  public static func encode(pages: [Page], strokes store: StrokeStore, images: ImageStore? = nil, newPageTemplate: PageTemplate = .gridDark) -> Data {
    var out = ByteWriter()
    out.bytes(magic)
    out.u16(UInt16(currentVersion))
    out.u16(0)
    out.u32(UInt32(pages.count))
    writeString(newPageTemplate.string, to: &out)
    for page in pages {
      let payload = encodePage(page, strokes: store.strokes(on: page.id)?.strokes ?? [], images: images?.images(on: page.id) ?? [])
      out.u32(UInt32(payload.count))
      out.bytes(payload)
    }
    out.u32(CRC32.checksum(out.data))
    return out.data
  }

  static func encodePage(_ page: Page, strokes: [Stroke], images: [ImageItem] = []) -> Data {
    var w = ByteWriter()
    withUnsafeBytes(of: page.id.raw.uuid) { w.bytes(Data($0)) }
    w.f64(page.size.x)
    w.f64(page.size.y)
    w.u32(InkColor(page.paper.fill).packed)
    switch page.paper.ruling {
    case .none:
      w.u8(0)
    case .grid(let spacing, let lineWidth, let color):
      w.u8(1)
      w.f64(spacing)
      w.f64(lineWidth)
      w.u32(InkColor(color).packed)
    case .lined(let spacing, let lineWidth, let color):
      w.u8(2)
      w.f64(spacing)
      w.f64(lineWidth)
      w.u32(InkColor(color).packed)
    }
    switch page.background {
    case .template(let template):
      w.u8(1)
      writeString(template.string, to: &w)
    case .custom:
      w.u8(0)
    case .pdf(let ref):
      w.u8(2)
      w.bytes(Data(ref.asset.bytes))
      w.varint(UInt64(ref.index))
    }
    w.varint(UInt64(strokes.count))
    guard !strokes.isEmpty else {
      encodeImages(images, into: &w)
      return w.data
    }
    var previous: Int64 = 0
    for s in strokes {
      let id = Int64(bitPattern: s.id.raw)
      w.signedVarint(id &- previous)
      previous = id
    }
    for s in strokes { w.u32(s.color.packed) }
    for s in strokes { w.varint(UInt64(s.nodes.count)) }
    for s in strokes { for n in s.nodes { w.f32(n.x) } }
    for s in strokes { for n in s.nodes { w.f32(n.y) } }
    for s in strokes { for n in s.nodes { w.f32(n.r) } }
    let grouped = strokes.enumerated().filter { $0.element.group != $0.element.id }
    if !grouped.isEmpty {
      w.u8(1)
      w.varint(UInt64(grouped.count))
      var previous = 0
      for (i, s) in grouped {
        w.varint(UInt64(i - previous))
        previous = i
        w.signedVarint(Int64(bitPattern: s.group.raw) &- Int64(bitPattern: s.id.raw))
      }
    }
    encodeImages(images, into: &w)
    return w.data
  }

  /// Extension tag 2. A page without strokes still has its extensions (the count of strokes is zero, then the tag).
  private static func encodeImages(_ images: [ImageItem], into w: inout ByteWriter) {
    guard !images.isEmpty else { return }
    w.u8(2)
    w.varint(UInt64(images.count))
    for image in images {
      w.u64(image.id.raw)
      w.bytes(Data(image.asset.bytes))
      w.varint(UInt64(image.pixelWidth))
      w.varint(UInt64(image.pixelHeight))
      w.f64(image.center.x)
      w.f64(image.center.y)
      w.f64(image.width)
      w.f64(image.angle)
    }
    // Extension tag 3: the crops (only of the images that have one: a page without any writes nothing more).
    let cropped = images.filter { !$0.crop.isFull }
    guard !cropped.isEmpty else { return }
    w.u8(3)
    w.varint(UInt64(cropped.count))
    for image in cropped {
      w.u64(image.id.raw)
      w.f64(image.crop.x0)
      w.f64(image.crop.y0)
      w.f64(image.crop.x1)
      w.f64(image.crop.y1)
    }
  }

  /// Tag 3 read: the crops by image id (an id that is not there is ignored).
  private static func decodeCrops(_ r: inout ByteReader) throws -> [UInt64: CropRect] {
    let k = try r.count()
    var out: [UInt64: CropRect] = [:]
    for _ in 0..<k {
      let id = try r.u64()
      let crop = CropRect(x0: try r.f64(), y0: try r.f64(), x1: try r.f64(), y1: try r.f64())
      guard crop.isValid else { throw Failure.corrupt("image crop") }
      out[id] = crop
    }
    return out
  }

  private static func decodeImages(_ r: inout ByteReader) throws -> [ImageItem] {
    let k = try r.count()
    var out: [ImageItem] = []
    out.reserveCapacity(k)
    for _ in 0..<k {
      let id = try r.u64()
      guard id != 0, let asset = AssetID(bytes: Array(try r.bytes(AssetID.byteCount))) else { throw Failure.corrupt("image identity") }
      let pw = Int(clamping: try r.varint()), ph = Int(clamping: try r.varint())
      let cx = try r.f64(), cy = try r.f64(), width = try r.f64(), angle = try r.f64()
      guard pw > 0, ph > 0, pw < 1 << 20, ph < 1 << 20, [cx, cy, width, angle].allSatisfy({ $0.isFinite }), width > 0 else { throw Failure.corrupt("image geometry") }
      out.append(ImageItem(id: ImageID(id), asset: asset, pixelWidth: pw, pixelHeight: ph, center: Vec2(cx, cy), width: width, angle: angle))
    }
    return out
  }

  // MARK: Decode

  public static func decode(_ data: Data) throws -> Contents {
    var r = ByteReader(data)
    guard data.count >= 4, try r.bytes(4) == magic else { throw Failure.badMagic }
    let version = Int(try r.u16())
    guard version >= 1 else { throw Failure.corrupt("version \(version)") }
    guard version <= currentVersion else { throw Failure.unsupportedVersion(version) }
    _ = try r.u16()
    guard data.count >= 16 else { throw Failure.truncated }
    var trailer = ByteReader(data, offset: data.count - 4)
    let expected = try trailer.u32()
    guard CRC32.checksum(data.prefix(data.count - 4)) == expected else { throw Failure.checksumMismatch }

    let pageCount = Int(try r.u32())
    guard pageCount <= r.remaining / 4 else { throw Failure.corrupt("page count \(pageCount) is larger than the file") }
    // Which layout: see the version history above.
    let templates = version >= 3 || (version == 2 && hasTemplateString(in: data, at: r.offset))
    let payloadVersion = pagePayloadVersion(ofArchive: version, templates: templates)
    var newPageTemplate: PageTemplate?
    if templates { newPageTemplate = PageTemplate(string: try readString(&r)) }
    var pages: [Page] = []
    var strokes: [PageID: [Stroke]] = [:]
    var images: [PageID: [ImageItem]] = [:]
    for _ in 0..<pageCount {
      let length = Int(try r.u32())
      guard length <= r.remaining - 4 else { throw Failure.truncated }
      var page = ByteReader(try r.bytes(length))
      let decoded = try decodePageContent(&page, strokes: true, images: true, payloadVersion: payloadVersion)
      pages.append(decoded.page)
      if !decoded.strokes.isEmpty { strokes[decoded.page.id] = decoded.strokes }
      if !decoded.images.isEmpty { images[decoded.page.id] = decoded.images }
    }
    guard r.remaining == 4 else { throw Failure.corrupt("\(r.remaining - 4) stray bytes after the last page") }
    return Contents(pages: pages, strokes: strokes, images: images, newPageTemplate: newPageTemplate)
  }

  /// A page payload read as the page and its strokes (the manifest's headers and the stroke source use this: images are not read).
  static func decodePage(_ r: inout ByteReader, payloadVersion: Int = pagePayloadVersion) throws -> (Page, [Stroke]) {
    let d = try decodePageContent(&r, strokes: true, images: false, payloadVersion: payloadVersion)
    return (d.page, d.strokes)
  }

  struct DecodedPage {
    var page: Page
    var strokes: [Stroke]
    var images: [ImageItem]
  }

  /// A page payload read for what is wanted of it: the strokes (the columns are skipped over when not), the images (the extension that
  /// follows the strokes' is not even looked at when not).
  ///
  /// `payloadVersion` is the payload's (`pagePayloadVersion`). `strict` is for telling layouts apart by trying one: the template block must
  /// be 0 or 1 and a canonical string, the images extension is always parsed, and the payload must be consumed to its last byte.
  static func decodePageContent(_ r: inout ByteReader, strokes wantStrokes: Bool, images wantImages: Bool, payloadVersion: Int = pagePayloadVersion, strict: Bool = false) throws -> DecodedPage {
    let uuidBytes = try r.bytes(16)
    let uuid = uuidBytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    let size = Vec2(try r.f64(), try r.f64())
    guard size.x > 0, size.y > 0, size.x.isFinite, size.y.isFinite else { throw Failure.corrupt("page size") }
    let fill = rgba(InkColor(packed: try r.u32()))
    let ruling: Ruling
    switch try r.u8() {
    case 0:
      ruling = .none
    case 1:
      let spacing = try r.f64()
      let lineWidth = try r.f64()
      ruling = .grid(spacing: spacing, lineWidth: lineWidth, color: rgba(InkColor(packed: try r.u32())))
    case 2 where payloadVersion >= 2:
      let spacing = try r.f64()
      let lineWidth = try r.f64()
      ruling = .lined(spacing: spacing, lineWidth: lineWidth, color: rgba(InkColor(packed: try r.u32())))
    default:
      throw Failure.corrupt("ruling kind")
    }
    let paper = PaperSpec(fill: fill, ruling: ruling)
    let page: Page
    if payloadVersion >= 2 {
      let has = try r.u8()
      if strict && has > (payloadVersion >= 3 ? 2 : 1) { throw Failure.corrupt("template flag") }
      if has == 2 && payloadVersion >= 3 {
        guard let asset = AssetID(bytes: Array(try r.bytes(AssetID.byteCount))) else { throw Failure.corrupt("pdf asset") }
        let index = Int(clamping: try r.varint())
        guard index < 1 << 24 else { throw Failure.corrupt("pdf page index") }
        page = Page(id: PageID(uuid), size: size, background: .pdf(PDFPageRef(asset: asset, index: index)))
      } else if has == 1 {
        let string = try readString(&r)
        if strict && !PageTemplate.isCanonical(string) { throw Failure.corrupt("template string") }
        page = Page(id: PageID(uuid), size: size, background: .template(PageTemplate(string: string)))
      } else {
        page = Page(id: PageID(uuid), size: size, paper: paper)
      }
    } else if let template = PageTemplate.matching(paper, pageWidth: size.x) {
      // Payload version 1 stored no template, but its papers were these templates': give them back.
      page = Page(id: PageID(uuid), size: size, background: .template(template))
    } else {
      page = Page(id: PageID(uuid), size: size, paper: paper)
    }
    let n = try r.count()
    var out: [Stroke] = []
    if n > 0 {
      var ids: [UInt64] = []
      ids.reserveCapacity(n)
      var previous: Int64 = 0
      for _ in 0..<n {
        previous = previous &+ (try r.signedVarint())
        ids.append(UInt64(bitPattern: previous))
      }
      var colors: [InkColor] = []
      for _ in 0..<n { colors.append(InkColor(packed: try r.u32())) }
      var counts: [Int] = []
      var total = 0
      for _ in 0..<n {
        let c = try r.count()
        counts.append(c)
        total += c
        guard total <= r.remaining else { throw Failure.corrupt("node counts") }
      }
      guard r.remaining >= total * 12 else { throw Failure.truncated }
      if wantStrokes {
        var xs: [Float] = [], ys: [Float] = [], rs: [Float] = []
        xs.reserveCapacity(total); ys.reserveCapacity(total); rs.reserveCapacity(total)
        for _ in 0..<total { xs.append(try r.f32()) }
        for _ in 0..<total { ys.append(try r.f32()) }
        for _ in 0..<total { rs.append(try r.f32()) }
        out.reserveCapacity(n)
        var at = 0
        for i in 0..<n {
          let nodes = (at..<(at + counts[i])).map { StrokeNode(x: xs[$0], y: ys[$0], r: rs[$0]) }
          at += counts[i]
          out.append(Stroke(id: StrokeID(ids[i]), color: colors[i], nodes: nodes))
        }
      } else {
        _ = try r.bytes(total * 12)
      }
    }
    // The extensions, each a tag and its data, in the order they were added; a tag this reader does not know ends them.
    var images: [ImageItem] = []
    extensions: while r.remaining > 0 {
      switch try r.u8() {
      case 1:
        let k = try r.count()
        var index = 0
        for _ in 0..<k {
          index += Int(try r.varint())
          let delta = try r.signedVarint()
          guard index < n else { throw Failure.corrupt("union group index") }
          // (Applied only when the strokes were read; the bytes are consumed either way.)
          if wantStrokes {
            let own = Int64(bitPattern: out[index].id.raw)
            out[index] = Stroke(id: out[index].id, color: out[index].color, nodes: out[index].nodes, group: StrokeID(UInt64(bitPattern: own &+ delta)))
          }
        }
      case 2:
        guard wantImages || strict else { break extensions }
        let decoded = try decodeImages(&r)
        if wantImages { images = decoded }
      case 3:
        guard wantImages || strict else { break extensions }
        let crops = try decodeCrops(&r)
        if wantImages { for i in images.indices { if let crop = crops[images[i].id.raw] { images[i].crop = crop } } }
      default:
        break extensions
      }
    }
    if strict && r.remaining != 0 { throw Failure.corrupt("page payload layout") }
    return DecodedPage(page: page, strokes: out, images: images)
  }

  static func writeString(_ string: String, to w: inout ByteWriter) {
    let utf8 = Data(string.utf8)
    w.varint(UInt64(utf8.count))
    w.bytes(utf8)
  }

  static func readString(_ r: inout ByteReader) throws -> String {
    let length = try r.varint()
    guard length <= UInt64(r.remaining) else { throw Failure.truncated }
    guard let string = String(data: try r.bytes(Int(length)), encoding: .utf8) else { throw Failure.corrupt("template string") }
    return string
  }

  /// Whether a canonical template string (one of ravenh's six, as `PageTemplate.string` writes them) sits at `offset`: what tells
  /// the templates' layout from the images-only one where both have the same version number.
  static func hasTemplateString(in data: Data, at offset: Int) -> Bool {
    var peek = ByteReader(data, offset: offset)
    guard let string = try? readString(&peek) else { return false }
    return PageTemplate.isCanonical(string)
  }

  private static func rgba(_ c: InkColor) -> RGBA {
    RGBA(Double(c.red) / 255, Double(c.green) / 255, Double(c.blue) / 255, Double(c.alpha) / 255)
  }
}

extension NotebookArchive.Contents {
  /// Replaces the notebook's pages and the store's strokes (and images, if there is an image store) with these.
  public func apply(to document: Document, strokes store: StrokeStore, images imageStore: ImageStore? = nil) {
    store.removeAll()
    imageStore?.removeAll()
    document.replacePages(pages, newPageTemplate: newPageTemplate)
    for page in pages {
      if let list = strokes[page.id] { store.append(contentsOf: list, to: page.id) }
      if let list = images[page.id], let imageStore { imageStore.append(list, to: page.id) }
    }
  }
}

/// A notebook file on disk: atomic writes, so a crash mid-save leaves the old file.
public enum NotebookFile {
  public static func save(document: Document, strokes: StrokeStore, images: ImageStore? = nil, to url: URL) throws {
    try NotebookArchive.encode(document: document, strokes: strokes, images: images).write(to: url, options: .atomic)
  }

  /// A notebook directory (generation 2, read whole here) or a single file (generation 1).
  public static func load(from url: URL) throws -> NotebookArchive.Contents {
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
      return try NotebookStorage.readAll(at: url)
    }
    return try NotebookArchive.decode(try Data(contentsOf: url))
  }
}
