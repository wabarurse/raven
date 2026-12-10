import Foundation

/// The notebook on disk: pages and their strokes in page units, nothing else (no zoom, no camera).
///
/// Generation 1 of the notebook file (one file, read and written whole; generation 2, a directory with a file per
/// page, is `NotebookPackage`, and `NotebookFile.load` reads both).
///
/// Format "RINK", version 1, little-endian, column-oriented:
///
///     "RINK"  u16 version  u16 flags(0)  u32 pageCount
///     pageCount x ( u32 length  payload[length] )
///     u32 CRC-32 of every byte before it
///
///     page payload: uuid[16]  f64 width  f64 height
///                   paper: rgba8 fill, u8 ruling (0 none, 1 grid), grid: f64 spacing, f64 lineWidth, rgba8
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
///                   (bytes after what this version knows are skipped: the length frames the payload)
///
/// Columns keep like values together (a later version can delta- or quantise-code a column
/// without touching the rest) and the per-page frames let a reader load pages lazily, which step 2
/// does not need yet (it loads them all). Floats are written bit for bit, so a round trip is exact.
/// Versions: a file with a higher version than `currentVersion` is refused with `.unsupportedVersion`,
/// never half read; a lower one is read by the code for its version. Version 2 (ink step 6) adds the images extension (tag 2) to the
/// page payload; a version 1 file has none and reads unchanged.
public enum NotebookArchive {
  public static let currentVersion = 2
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

    public init(pages: [Page], strokes: [PageID: [Stroke]], images: [PageID: [ImageItem]] = [:]) {
      self.pages = pages
      self.strokes = strokes
      self.images = images
    }
  }

  // MARK: Encode

  public static func encode(document: Document, strokes: StrokeStore, images: ImageStore? = nil) -> Data {
    encode(pages: document.pages, strokes: strokes, images: images)
  }

  public static func encode(pages: [Page], strokes store: StrokeStore, images: ImageStore? = nil) -> Data {
    var out = ByteWriter()
    out.bytes(magic)
    out.u16(UInt16(currentVersion))
    out.u16(0)
    out.u32(UInt32(pages.count))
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
    var pages: [Page] = []
    var strokes: [PageID: [Stroke]] = [:]
    var images: [PageID: [ImageItem]] = [:]
    for _ in 0..<pageCount {
      let length = Int(try r.u32())
      guard length <= r.remaining - 4 else { throw Failure.truncated }
      var page = ByteReader(try r.bytes(length))
      let decoded = try decodePageContent(&page, strokes: true, images: true)
      pages.append(decoded.page)
      if !decoded.strokes.isEmpty { strokes[decoded.page.id] = decoded.strokes }
      if !decoded.images.isEmpty { images[decoded.page.id] = decoded.images }
    }
    guard r.remaining == 4 else { throw Failure.corrupt("\(r.remaining - 4) stray bytes after the last page") }
    return Contents(pages: pages, strokes: strokes, images: images)
  }

  /// A page payload read as the page and its strokes (the manifest's headers and the stroke source use this: images are not read).
  static func decodePage(_ r: inout ByteReader) throws -> (Page, [Stroke]) {
    let d = try decodePageContent(&r, strokes: true, images: false)
    return (d.page, d.strokes)
  }

  struct DecodedPage {
    var page: Page
    var strokes: [Stroke]
    var images: [ImageItem]
  }

  /// A page payload read for what is wanted of it: the strokes (the columns are skipped over when not), the images (the extension that
  /// follows the strokes' is not even looked at when not).
  static func decodePageContent(_ r: inout ByteReader, strokes wantStrokes: Bool, images wantImages: Bool) throws -> DecodedPage {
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
    default:
      throw Failure.corrupt("ruling kind")
    }
    let page = Page(id: PageID(uuid), size: size, paper: PaperSpec(fill: fill, ruling: ruling))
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
        guard wantImages else { break extensions }
        images = try decodeImages(&r)
      default:
        break extensions
      }
    }
    return DecodedPage(page: page, strokes: out, images: images)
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
    document.replacePages(pages)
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
