import Foundation

/// The notebook on disk: pages and their strokes in page units, nothing else (no zoom, no camera).
///
/// Generation 1 of the notebook file (one file, read and written whole; generation 2, a directory with a file per
/// page, is `NotebookPackage`, and `NotebookFile.load` reads both).
///
/// Format "RINK", version 2, little-endian, column-oriented:
///
///     "RINK"  u16 version  u16 flags(0)  u32 pageCount
///     v2 only: string newPageTemplate   (varint byte count, utf8: ravenh's template string, e.g. "grid-dark";
///                                        the template pages added next get)
///     pageCount x ( u32 length  payload[length] )
///     u32 CRC-32 of every byte before it
///
///     page payload: uuid[16]  f64 width  f64 height
///                   paper: rgba8 fill, u8 ruling (0 none, 1 grid, 2 lined; 2 is v2 only),
///                          grid or lined: f64 spacing, f64 lineWidth, rgba8
///                   v2 only: u8 hasTemplate, then if 1: string template (the page's template, ravenh's string)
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
///                   (bytes after what this version knows are skipped: the length frames the payload)
///
/// Columns keep like values together (a later version can delta- or quantise-code a column
/// without touching the rest) and the per-page frames let a reader load pages lazily, which step 2
/// does not need yet (it loads them all). Floats are written bit for bit, so a round trip is exact.
/// Versions: a file with a higher version than `currentVersion` is refused with `.unsupportedVersion`,
/// never half read; a lower one is read by the code for its version.
///
/// Version 2 (step 1's owner feedback, page templates) added the template strings and the lined
/// ruling. A version 1 file has no template strings: a page whose paper is exactly one of the
/// templates' (the only papers version 1 ever wrote: blank dark and grid dark, at its own width)
/// loads as that template, any other paper loads as a custom paper exactly as stored; and the file
/// leaves the document's new-page template as it is (the app's default, grid dark, or the last one picked).
///
/// The page payload has its own version (`pagePayloadVersion`): the notebook directory
/// (`NotebookPackage`) embeds it, version 2 packages with payload 1 and version 3 with payload 2.
public enum NotebookArchive {
  public static let currentVersion = 2
  /// The version of what `encodePage` writes.
  public static let pagePayloadVersion = 2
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
      case .unsupportedVersion(let v): return "notebook file version \(v) is newer than this app reads (\(NotebookArchive.currentVersion))"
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
    /// The template pages added next get; nil for a version 1 file (it stored none).
    public var newPageTemplate: PageTemplate?

    public init(pages: [Page], strokes: [PageID: [Stroke]], newPageTemplate: PageTemplate? = nil) {
      self.pages = pages
      self.strokes = strokes
      self.newPageTemplate = newPageTemplate
    }
  }

  // MARK: Encode

  public static func encode(document: Document, strokes: StrokeStore) -> Data {
    encode(pages: document.pages, strokes: strokes, newPageTemplate: document.newPageTemplate)
  }

  public static func encode(pages: [Page], strokes store: StrokeStore, newPageTemplate: PageTemplate = .gridDark) -> Data {
    var out = ByteWriter()
    out.bytes(magic)
    out.u16(UInt16(currentVersion))
    out.u16(0)
    out.u32(UInt32(pages.count))
    writeString(newPageTemplate.string, to: &out)
    for page in pages {
      let payload = encodePage(page, strokes: store.strokes(on: page.id)?.strokes ?? [])
      out.u32(UInt32(payload.count))
      out.bytes(payload)
    }
    out.u32(CRC32.checksum(out.data))
    return out.data
  }

  static func encodePage(_ page: Page, strokes: [Stroke]) -> Data {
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
    if let template = page.background.templateString {
      w.u8(1)
      writeString(template, to: &w)
    } else {
      w.u8(0)
    }
    w.varint(UInt64(strokes.count))
    guard !strokes.isEmpty else { return w.data }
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
    return w.data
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
    var newPageTemplate: PageTemplate?
    if version >= 2 { newPageTemplate = PageTemplate(string: try readString(&r)) }
    var pages: [Page] = []
    var strokes: [PageID: [Stroke]] = [:]
    for _ in 0..<pageCount {
      let length = Int(try r.u32())
      guard length <= r.remaining - 4 else { throw Failure.truncated }
      var page = ByteReader(try r.bytes(length))
      let (decoded, pageStrokes) = try decodePage(&page, version: version)
      pages.append(decoded)
      if !pageStrokes.isEmpty { strokes[decoded.id] = pageStrokes }
    }
    guard r.remaining == 4 else { throw Failure.corrupt("\(r.remaining - 4) stray bytes after the last page") }
    return Contents(pages: pages, strokes: strokes, newPageTemplate: newPageTemplate)
  }

  /// `version` is the page payload's (`pagePayloadVersion`).
  static func decodePage(_ r: inout ByteReader, version: Int = pagePayloadVersion) throws -> (Page, [Stroke]) {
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
    case 2 where version >= 2:
      let spacing = try r.f64()
      let lineWidth = try r.f64()
      ruling = .lined(spacing: spacing, lineWidth: lineWidth, color: rgba(InkColor(packed: try r.u32())))
    default:
      throw Failure.corrupt("ruling kind")
    }
    let paper = PaperSpec(fill: fill, ruling: ruling)
    let page: Page
    if version >= 2 {
      if try r.u8() == 1 {
        page = Page(id: PageID(uuid), size: size, background: .template(PageTemplate(string: try readString(&r))))
      } else {
        page = Page(id: PageID(uuid), size: size, paper: paper)
      }
    } else if let template = PageTemplate.matching(paper, pageWidth: size.x) {
      // Version 1 stored no template, but its papers were these templates': give them back.
      page = Page(id: PageID(uuid), size: size, background: .template(template))
    } else {
      page = Page(id: PageID(uuid), size: size, paper: paper)
    }
    let n = try r.count()
    guard n > 0 else { return (page, []) }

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
    var xs: [Float] = [], ys: [Float] = [], rs: [Float] = []
    xs.reserveCapacity(total); ys.reserveCapacity(total); rs.reserveCapacity(total)
    for _ in 0..<total { xs.append(try r.f32()) }
    for _ in 0..<total { ys.append(try r.f32()) }
    for _ in 0..<total { rs.append(try r.f32()) }

    var out: [Stroke] = []
    out.reserveCapacity(n)
    var at = 0
    for i in 0..<n {
      let nodes = (at..<(at + counts[i])).map { StrokeNode(x: xs[$0], y: ys[$0], r: rs[$0]) }
      at += counts[i]
      out.append(Stroke(id: StrokeID(ids[i]), color: colors[i], nodes: nodes))
    }
    if r.remaining > 0, try r.u8() == 1 {
      let k = try r.count()
      var index = 0
      for _ in 0..<k {
        index += Int(try r.varint())
        let delta = try r.signedVarint()
        guard index < out.count else { throw Failure.corrupt("union group index") }
        let own = Int64(bitPattern: out[index].id.raw)
        out[index] = Stroke(id: out[index].id, color: out[index].color, nodes: out[index].nodes, group: StrokeID(UInt64(bitPattern: own &+ delta)))
      }
    }
    return (page, out)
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

  private static func rgba(_ c: InkColor) -> RGBA {
    RGBA(Double(c.red) / 255, Double(c.green) / 255, Double(c.blue) / 255, Double(c.alpha) / 255)
  }
}

extension NotebookArchive.Contents {
  /// Replaces the notebook's pages and the store's strokes with these.
  public func apply(to document: Document, strokes store: StrokeStore) {
    store.removeAll()
    document.replacePages(pages, newPageTemplate: newPageTemplate)
    for page in pages {
      if let list = strokes[page.id] { store.append(contentsOf: list, to: page.id) }
    }
  }
}

/// A notebook file on disk: atomic writes, so a crash mid-save leaves the old file.
public enum NotebookFile {
  public static func save(document: Document, strokes: StrokeStore, to url: URL) throws {
    try NotebookArchive.encode(document: document, strokes: strokes).write(to: url, options: .atomic)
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
