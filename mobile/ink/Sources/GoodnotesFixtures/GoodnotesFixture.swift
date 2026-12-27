import CoreGraphics
import ImageIO
import Foundation
import GoodnotesDecoder

/// A synthetic `.goodnotes` file, built from a description, in the layout the decoder reads (see `GoodnotesReader`). Small by construction: a handful of items,
/// invented coordinates, a generated PDF. Nothing in it is anyone's notes.
public final class GoodnotesFixture {
  public enum Item {
    /// A variable-width stroke: start node, then (control, end) nodes.
    case stroke(color: GNColor, start: GNNode, segments: [(GNNode, GNNode)], z: Int, offset: GNPoint = GNPoint(0, 0))
    case line(color: GNColor, from: GNPoint, to: GNPoint, width: Float, z: Int, offset: GNPoint = GNPoint(0, 0))
    /// An erased item (the tombstone Goodnotes keeps).
    case tombstone(z: Int)
    /// A stroke whose path arrays are empty (live but draws nothing).
    case emptyStroke(z: Int)
    /// An item of a class the decoder does not know.
    case unknown(kind: Int, z: Int)
    /// A stroke whose field 6 holds a field beside the move offset (what a lasso turn or resize might store).
    case transformedStroke(z: Int)
    /// A picture (the owner's cs348 layout: the picture is the second record's field 1): its attachment (a JPEG in `attachments`), top-left and size in page units.
    case picture(attachment: String, topLeft: GNPoint, size: GNPoint, z: Int)
    /// A picture that also holds a field for a turn (7), which the decoder does not know.
    case turnedPicture(attachment: String, topLeft: GNPoint, size: GNPoint, z: Int)
    /// A class 1 stroke in the pen-data layout: commands 4 and 5, with the extra floats (a moveTo's one, a quadTo's three after its end node).
    case tiltStroke(color: GNColor, start: GNNode, segments: [(GNNode, GNNode)], z: Int)
    /// A class 4 stroke: the header float (pen diameter, or -1), the commands and the floats they read.
    case pathStroke(color: GNColor, diameter: Float, commands: [UInt16], move: [Float], quads: [Float], z: Int)
    /// A highlighter: a shape-layout item with a path (commands 0 and 1) at the header's diameter and item field 5 = 1.
    case highlighter(color: GNColor, diameter: Float, commands: [UInt16], points: [Float], quads: [Float], z: Int)
    /// A line with more than two points, as the shape tool stores it (item field 9, field 1 a list of points).
    case polyline(color: GNColor, points: [GNPoint], width: Float, z: Int)
    /// A rectangle shape (item field 9, field 3: centre and size).
    case rectangle(color: GNColor, center: GNPoint, size: GNPoint, width: Float, z: Int)
    /// A circle shape (item field 9, field 4: centre, radii, turn).
    case circle(color: GNColor, center: GNPoint, radii: GNPoint, angle: Float, width: Float, z: Int)
    /// A shape item whose field 9 holds only the given field (a shape this importer does not know).
    case otherShape(field: Int, z: Int)
    /// A picture whose descriptor carries the extra fields an edited picture's does (6, 7, 11 ids and 12, 13 pairs of ids) and whose message names another file in field 7.
    case editedPicture(attachment: String, topLeft: GNPoint, size: GNPoint, z: Int)
    /// A picture placed with a turn: `size` is the size before the turn, the frame 2 written is the bounding rectangle of the turned picture.
    case rotatedPicture(attachment: String, center: GNPoint, size: GNPoint, angle: Float, z: Int)
    /// A text box: its frames, a colour and the text as RTF (the pair's second record holds it in field 8).
    case textBox(center: GNPoint, size: GNPoint, rtf: String)
    /// A pair whose second record is another kind of object: the message is in `field` (the picture is 1, the stroke 7), holding a string.
    case otherObject(field: Int)
    /// A pair whose second record is not a protobuf message at all.
    case garbage
    /// A record on its own after the pairs (a descriptor with no item).
    case strayDescriptor
  }

  public struct Page {
    public var id: String
    public var order: String
    public var size = GNPoint(1122, 1452)
    public var items: [Item]
    /// The id of the paper's attachment (a PDF); nil for plain paper.
    public var attachment: String? = "00000000-0000-4000-8000-0000000000A1"
    public var removed = false
    /// Removed, then taken back out of the trash: a removal record, then a later one whose register is 0 (its value left out, as protobuf does).
    public var restored = false
    /// Moved in the page list after it was made: the new places, in log order, each a page-order record (kind 55, field 3 = {1: order, 2: its clock}) like the owner's.
    public var movedTo: [String] = []
    /// The paper's fields 5 and 6 (1 and 1 in every paper of the owner's file).
    public var paperFields: (UInt64, UInt64) = (1, 1)
    /// The page's own paper colour (page field 17); nil: the fixture's default blue-grey.
    public var colour: GNColor?
    /// Leaves the note file out of the zip (a broken file).
    public var omitNote = false

    public init(id: String, order: String, items: [Item], size: GNPoint = GNPoint(1122, 1452), attachment: String? = "00000000-0000-4000-8000-0000000000A1", removed: Bool = false, omitNote: Bool = false) {
      self.id = id
      self.order = order
      self.items = items
      self.size = size
      self.attachment = attachment
      self.removed = removed
      self.omitNote = omitNote
    }
  }

  public var title = "Fixture notebook"
  /// The Goodnotes document's own id (the id of its title record): two fixtures with different ids are different notebooks.
  public var documentID = "00000000-0000-4000-8000-0000000000D0"
  public var pages: [Page] = []
  /// Extra event records of kinds the decoder does not know (field number, id).
  public var unknownEventKinds: [Int] = []
  /// A document made from an imported PDF: the attachment files are stored under other names, named by `index.attachments.pb`, and no attachment record is in the log.
  public var indexedAttachments = false

  /// A PDF per attachment id.
  public var attachments: [String: [UInt8]] = ["00000000-0000-4000-8000-0000000000A1": GoodnotesFixture.makePDF(width: 612, height: 792)]
  public var shuffleNoteRecords = true

  public init() {}

  /// A page id and its note's: the note's id is the page's with the last byte one higher.
  public static func pageID(_ n: Int) -> String { String(format: "11111111-2222-4333-8444-5555555500%02X", n * 2) }
  public static func noteID(forPage id: String) -> String { String(id.dropLast(2)) + String(format: "%02X", (UInt8(id.suffix(2), radix: 16) ?? 0) &+ 1) }

  // MARK: Building the zip

  public func data() -> Data {
    var zip = ZipWriter()
    zip.add("document.info.pb", [])
    zip.add("schema.pb", [0x08, 0x18])
    zip.add("index.events.pb", ProtoWriter.delimited(eventRecords()))
    for page in pages where !page.omitNote {
      zip.add("notes/\(Self.noteID(forPage: page.id))", noteFile(page))
    }
    for (id, bytes) in attachments { zip.add(indexedAttachments ? "attachments/FILE-\(id)" : "attachments/\(id)", bytes) }
    if indexedAttachments {
      zip.add("index.attachments.pb", ProtoWriter.delimited(attachments.keys.sorted().map { id in
        var w = ProtoWriter()
        w.string(1, id)
        w.string(2, "attachments/FILE-\(id)")
        return w.bytes
      }))
    }
    zip.add("thumbnail.jpg", [0xFF, 0xD8, 0xFF, 0xD9], deflate: false)
    return zip.data()
  }

  public func write(to url: URL) throws { try data().write(to: url) }

  func eventRecords() -> [[UInt8]] {
    var records: [[UInt8]] = []
    func record(_ id: String, kind: Int, _ build: (inout ProtoWriter) -> Void) {
      var w = ProtoWriter()
      w.string(1, id)
      w.message(kind, build)
      records.append(w.bytes)
    }
    record(documentID, kind: 31) { m in m.message(2) { $0.string(1, title) }; m.double(10, 1_700_000_000_000) }
    record("00000000-0000-4000-8000-0000000000D1", kind: 10) { $0.string(2, "view state"); $0.double(10, 1_900_000_000_000) }
    for id in attachments.keys.sorted() where !indexedAttachments {
      record(id, kind: 6) { $0.string(1, id); $0.string(2, id) }
    }
    var papers: [String: Page] = [:]
    for page in pages { papers[Self.paperID(for: page)] = page }
    for (id, page) in papers.sorted(by: { $0.key < $1.key }) {
      record(id, kind: 2) { m in
        m.string(2, id)
        if let a = page.attachment { m.string(4, a) }
        m.varint(5, page.paperFields.0)
        m.varint(6, page.paperFields.1)
        m.message(8) { $0.float(1, Float(page.size.x)); $0.float(2, Float(page.size.y)) }
      }
    }
    for (n, page) in pages.enumerated() {
      record(page.id, kind: 54) { m in
        m.string(2, page.id)
        m.double(10, 1_700_000_100_000 + Double(n) * 1000)
        m.message(3) { $0.string(1, Self.paperID(for: page)) }
        m.message(4) { $0.string(1, page.order) }
        // A page colour: a register holding a pair of colours (the first is used for plain paper).
        m.message(17) { reg in reg.message(1) { v in v.message(2) { pair in pair.message(1) { c in (page.colour.map { [$0.r, $0.g, $0.b, $0.a] } ?? [0.1, 0.2, 0.3, 1]).enumerated().forEach { c.float($0.offset + 1, $0.element) } } } } }
      }
      record(Self.noteID(forPage: page.id), kind: 102) { $0.string(1, Self.noteID(forPage: page.id)) }
      // The trash flag is a register like the owner's: field 3 = {1: value, 2: its clock}.
      if page.removed || page.restored { record(page.id, kind: 56) { m in m.string(2, page.id); m.message(3) { $0.varint(1, 1); $0.message(2) { $0.varint(1, 1); $0.varint(2, 7) } } } }
      if page.restored { record(page.id, kind: 56) { m in m.string(2, page.id); m.message(3) { $0.message(2) { $0.varint(1, 2); $0.varint(2, 8) } } } }
      for (k, order) in page.movedTo.enumerated() { record(page.id, kind: 55) { m in m.string(2, page.id); m.message(3) { $0.string(1, order); $0.message(2) { $0.varint(1, UInt64(k + 3)); $0.varint(2, 9) } } } }
      record("0000000A-0000-4000-8000-\(Self.hex12(page.id))", kind: 104) { $0.string(2, "search unit") }
    }
    for kind in unknownEventKinds { record("00000000-0000-4000-8000-00000000EE\(String(format: "%02X", kind % 256))", kind: kind) { $0.string(1, "?") } }
    return records
  }

  /// Twelve hex digits made from a string (stable between runs).
  static func hex12(_ s: String) -> String {
    var h: UInt64 = 1469598103934665603
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
    return String(format: "%012llX", h & 0xFFFFFFFFFFFF)
  }

  static func paperID(for page: Page) -> String {
    let key = "\(page.size.x)x\(page.size.y)|\(page.attachment ?? "none")|\(page.paperFields.0),\(page.paperFields.1)"
    return "00000000-0000-4000-8000-\(hex12(key))"
  }

  func noteFile(_ page: Page) -> [UInt8] {
    var pairs: [(descriptor: [UInt8], item: [UInt8])] = []
    var stray: [[UInt8]] = []
    for (n, item) in page.items.enumerated() {
      let id = "99999999-8888-4777-8666-\(Self.hex12(page.id).prefix(8))\(String(format: "%04lX", n))"
      let records = itemRecords(item, id: id)
      if case .strayDescriptor = item { stray.append(records.descriptor) } else { pairs.append(records) }
    }
    if shuffleNoteRecords { pairs.reverse() }
    // A stray descriptor is one record at the end of the file, not a pair.
    return ProtoWriter.delimited(pairs.flatMap { [$0.descriptor, $0.item] } + stray)
  }

  func itemRecords(_ item: Item, id: String) -> (descriptor: [UInt8], item: [UInt8]) {
    func descriptor(attachment: String? = nil) -> [UInt8] {
      var d = ProtoWriter()
      d.string(1, id)
      d.message(2) { $0.varint(1, 3); $0.varint(2, 12345) }
      if let attachment { d.string(4, attachment) }
      d.varint(8, 77)
      d.varint(9, 1)
      d.varint(14, 5381)
      d.varint(16, 24)
      return d.bytes
    }
    switch item {
    case .picture(let attachment, let topLeft, let size, let z), .turnedPicture(let attachment, let topLeft, let size, let z), .editedPicture(let attachment, let topLeft, let size, let z):
      var turned = false
      var edited = false
      if case .turnedPicture = item { turned = true }
      if case .editedPicture = item { edited = true }
      var m = ProtoWriter()
      m.string(1, id)
      func frame(_ w: inout ProtoWriter, _ field: Int, _ origin: GNPoint) {
        w.message(field) { f in
          f.message(1) { $0.float(1, Float(origin.x)); $0.float(2, Float(origin.y)) }
          f.message(2) { $0.float(1, Float(size.x)); $0.float(2, Float(size.y)) }
        }
      }
      frame(&m, 2, topLeft)
      frame(&m, 3, GNPoint(topLeft.x + size.x / 2, topLeft.y + size.y / 2))
      m.string(4, attachment)
      m.message(5) { $0.message(1) { if z != 0 { $0.varint(1, UInt64(z)) }; $0.varint(2, 5) } }
      m.varint(6, 1)
      if turned { m.float(7, 0.5) }
      if edited { m.string(7, "00000000-0000-4000-8000-0000000000E7") }
      m.message(15) { $0.varint(1, 3) }
      m.varint(18, 24)
      var wrapper = ProtoWriter()
      wrapper.bytes(1, m.bytes)
      var head = descriptor(attachment: attachment)
      if edited {
        var d = ProtoWriter()
        d.string(1, id)
        d.message(2) { $0.varint(1, 3); $0.varint(2, 12345) }
        d.string(4, attachment)
        d.string(6, "D850F598-187D-5C1C-903A-0909F869BCB6")
        d.string(7, "A0308511-4409-500A-8254-312AB5DDF5B6")
        d.varint(8, 77)
        d.varint(9, 1)
        d.string(11, "239B156B-3D48-404E-85EF-F1C62471AFAA")
        d.message(12) { $0.string(1, "82789DA7-92D1-4B26-A3D5-FD6E78253E54"); $0.string(2, "A0C8CF6D-66D8-4608-BB2A-E13475D8D21B") }
        d.message(13) { $0.string(1, "82789DA7-92D1-4B26-A3D5-FD6E78253E54"); $0.string(2, "A0C8CF6D-66D8-4608-BB2A-E13475D8D21B") }
        d.varint(14, 5381)
        d.varint(16, 24)
        head = d.bytes
      }
      return (head, wrapper.bytes)
    case .rotatedPicture(let attachment, let center, let size, let angle, let z):
      var m = ProtoWriter()
      m.string(1, id)
      let boundW = Double(abs(Float(size.x) * cos(angle)) + abs(Float(size.y) * sin(angle)))
      let boundH = Double(abs(Float(size.x) * sin(angle)) + abs(Float(size.y) * cos(angle)))
      m.message(2) { f in
        f.message(1) { $0.float(1, Float(center.x - boundW / 2)); $0.float(2, Float(center.y - boundH / 2)) }
        f.message(2) { $0.float(1, Float(boundW)); $0.float(2, Float(boundH)) }
      }
      m.message(3) { f in
        f.message(1) { $0.float(1, Float(center.x)); $0.float(2, Float(center.y)) }
        f.message(2) { $0.float(1, Float(size.x)); $0.float(2, Float(size.y)) }
        f.float(3, angle)
      }
      m.string(4, attachment)
      m.message(5) { $0.message(1) { if z != 0 { $0.varint(1, UInt64(z)) }; $0.varint(2, 5) } }
      m.message(15) { $0.varint(1, 3) }
      m.varint(18, 24)
      var wrapper = ProtoWriter()
      wrapper.bytes(1, m.bytes)
      return (descriptor(attachment: attachment), wrapper.bytes)
    case .textBox(let center, let size, let rtf):
      var m = ProtoWriter()
      m.string(1, id)
      m.message(2) { f in
        f.message(1) { $0.float(1, Float(center.x - size.x / 2)); $0.float(2, Float(center.y - size.y / 2)) }
        f.message(2) { $0.float(1, Float(size.x)); $0.float(2, Float(size.y)) }
      }
      m.message(3) { f in
        f.message(1) { $0.float(1, Float(center.x)); $0.float(2, Float(center.y)) }
        f.message(2) { $0.float(1, Float(size.x)); $0.float(2, Float(size.y)) }
      }
      m.message(4) { $0.float(1, 1); $0.float(4, 1) }
      m.bytes(6, Array(rtf.utf8))
      m.float(10, 10)
      var wrapper = ProtoWriter()
      wrapper.bytes(8, m.bytes)
      return (descriptor(), wrapper.bytes)
    case .otherObject(let field):
      var m = ProtoWriter()
      m.string(1, id)
      m.string(2, "something else")
      var wrapper = ProtoWriter()
      wrapper.bytes(field, m.bytes)
      return (descriptor(), wrapper.bytes)
    case .garbage:
      return (descriptor(), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
    case .strayDescriptor:
      return (descriptor(), [])
    default:
      break
    }
    var deleted = false
    var kind: Int?
    var payload: [UInt8]
    var color: GNColor?
    var z = 0
    var offset = GNPoint(0, 0)
    var geometry: ((inout ProtoWriter) -> Void)?
    var extraOffsetField = false
    var field5: UInt64?
    switch item {
    case .stroke(let c, let start, let segments, let zz, let off):
      color = c; z = zz; offset = off; kind = 1
      payload = Self.strokeTpl(start: start, segments: segments)
    case .line(let c, let from, let to, let width, let zz, let off):
      color = c; z = zz; offset = off
      var t = TplWriter(format: ShapeItemDecoder.format)
      t.u16(2); t.f32(width); t.emptyArrays(2); t.emptyArrays(1); t.u16(1); t.emptyArrays(1)
      payload = t.image
      geometry = { g in
        g.message(1) { pts in
          pts.message(1) { $0.float(1, Float(from.x)); $0.float(2, Float(from.y)) }
          pts.message(1) { $0.float(1, Float(to.x)); $0.float(2, Float(to.y)) }
        }
        g.message(5) { $0.varint(2, 1) }
        g.float(15, width)
      }
    case .tombstone(let zz):
      deleted = true; z = zz; kind = 1; color = GNColor(1, 1, 1)
      payload = Self.strokeTpl(start: nil, segments: [])
    case .emptyStroke(let zz):
      z = zz; kind = 1; color = GNColor(1, 1, 1)
      payload = Self.strokeTpl(start: nil, segments: [])
    case .transformedStroke(let zz):
      color = GNColor(1, 1, 1); z = zz; kind = 1; extraOffsetField = true
      payload = Self.strokeTpl(start: GNNode(x: 1, y: 1, r: 1), segments: [])
    case .tiltStroke(let c, let start, let segments, let zz):
      color = c; z = zz; kind = 1
      var t = TplWriter(format: StrokeItemDecoder.format)
      t.u16(2)
      t.u16Array([4] + Array(repeating: 5, count: segments.count))
      t.floatArray([start.x, start.y, start.r, -0.32])
      t.floatArray(segments.flatMap { [$0.0.x, $0.0.y, $0.0.r, $0.1.x, $0.1.y, $0.1.r, -0.34, -0.33, 0.6] })
      t.u16Array([]); t.u16Array([]); t.emptyArrays(4); t.u16Array([])
      payload = t.image
    case .pathStroke(let c, let diameter, let commands, let move, let quads, let zz):
      color = c; z = zz; kind = 4
      var t = TplWriter(format: PathStrokeDecoder.format)
      t.u16(2); t.f32(diameter)
      t.u16Array(commands); t.floatArray(move); t.floatArray(quads)
      t.u16Array([]); t.u16Array([]); t.emptyArrays(4); t.u16Array([])
      payload = t.image
    case .highlighter(let c, let diameter, let commands, let points, let quads, let zz):
      color = c; z = zz; field5 = 1
      var t = TplWriter(format: ShapeItemDecoder.format)
      t.u16(2); t.f32(diameter); t.u16Array(commands)
      t.floatStructArray(width: 2, points); t.floatStructArray(width: 4, quads)
      t.u16(1); t.emptyArrays(1)
      payload = t.image
    case .polyline(let c, let points, let width, let zz):
      color = c; z = zz
      payload = Self.shapeTpl(width: width)
      geometry = { g in
        g.message(1) { pts in for p in points { pts.message(1) { $0.float(1, Float(p.x)); $0.float(2, Float(p.y)) } } }
        g.message(5) { $0.varint(2, 1) }
        g.float(15, width)
      }
    case .rectangle(let c, let center, let size, let width, let zz):
      color = c; z = zz
      payload = Self.shapeTpl(width: width)
      geometry = { g in
        g.message(3) { r in
          r.message(1) { $0.float(1, Float(center.x)); $0.float(2, Float(center.y)) }
          r.message(2) { $0.float(1, Float(size.x)); $0.float(2, Float(size.y)) }
        }
        g.message(5) { $0.varint(2, 1) }
        g.float(15, width)
      }
    case .circle(let c, let center, let radii, let angle, let width, let zz):
      color = c; z = zz
      payload = Self.shapeTpl(width: width)
      geometry = { g in
        g.message(4) { r in
          r.message(1) { $0.float(1, Float(center.x)); $0.float(2, Float(center.y)) }
          r.message(2) { $0.float(1, Float(radii.x)); $0.float(2, Float(radii.y)) }
          r.float(3, angle)
        }
        g.message(5) { $0.varint(2, 1) }
        g.float(15, 1.3)
      }
    case .otherShape(let field, let zz):
      color = GNColor(1, 1, 1); z = zz
      payload = Self.shapeTpl(width: 1.3)
      geometry = { g in
        g.message(field) { $0.message(1) { $0.float(1, 1); $0.float(2, 2) } }
        g.message(5) { $0.varint(2, 1) }
        g.float(15, 1.3)
      }
    case .picture, .turnedPicture, .editedPicture, .rotatedPicture, .textBox, .otherObject, .garbage, .strayDescriptor:
      fatalError("handled above")
    case .unknown(let k, let zz):
      z = zz; kind = k; color = GNColor(1, 1, 1)
      var t = TplWriter(format: "vA(v)")
      t.u16(1); t.u16Array([])
      payload = t.image
    }
    var d = ProtoWriter()
    d.string(1, id)
    d.message(2) { $0.varint(1, 3); $0.varint(2, 12345) }
    if deleted { d.varint(3, 1) }
    d.varint(8, 77)
    d.varint(9, 1)
    d.varint(14, 5381)
    d.varint(16, 24)
    var inner = ProtoWriter()
    inner.string(1, id)
    inner.bytes(2, AppleLZ4.encode(payload))
    if let kind { inner.varint(3, UInt64(kind)) }
    if let color { inner.message(4) { $0.float(1, color.r); $0.float(2, color.g); $0.float(3, color.b); $0.float(4, color.a) } }
    if extraOffsetField { inner.message(6) { $0.float(1, 5); $0.float(3, 0.5) } }
    if offset != GNPoint(0, 0) { inner.message(6) { if offset.x != 0 { $0.float(1, Float(offset.x)) }; if offset.y != 0 { $0.float(2, Float(offset.y)) } } }
    // The place in the z-order; a zero is left out, as protobuf does.
    inner.message(7) { m in m.message(1) { if z != 0 { $0.varint(1, UInt64(z)) }; $0.varint(2, 99) } }
    if let field5 { inner.varint(5, field5) }
    if let geometry { inner.message(9, geometry) } else { inner.bytes(9, []) }
    if deleted { inner.varint(14, 1) }
    inner.varint(21, 24)
    var wrapper = ProtoWriter()
    wrapper.bytes(7, inner.bytes)
    return (d.bytes, wrapper.bytes)
  }

  /// A shape item's tpl image: no commands (the geometry is in item field 9).
  static func shapeTpl(width: Float) -> [UInt8] {
    var t = TplWriter(format: ShapeItemDecoder.format)
    t.u16(2); t.f32(width); t.emptyArrays(3); t.u16(1); t.emptyArrays(1)
    return t.image
  }

  /// A stroke's tpl image; `start` nil gives the empty stroke (every array empty).
  public static func strokeTpl(start: GNNode?, segments: [(GNNode, GNNode)]) -> [UInt8] {
    var t = TplWriter(format: StrokeItemDecoder.format)
    t.u16(2)
    if let start {
      t.u16Array([0] + Array(repeating: 1, count: segments.count))
      t.floatArray([start.x, start.y, start.r])
      t.floatArray(segments.flatMap { [$0.0.x, $0.0.y, $0.0.r, $0.1.x, $0.1.y, $0.1.r] })
    } else {
      t.u16Array([]); t.floatArray([]); t.floatArray([])
    }
    // The outline arrays (A3...A9) are derived data and left empty.
    t.u16Array([]); t.u16Array([]); t.emptyArrays(4); t.u16Array([])
    return t.image
  }

  /// A small JPEG of the given size (for picture items), the same bytes every time.
  public static func makeJPEG(width: Int, height: Int) -> [UInt8] {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let out = NSMutableData()
    let destination = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return [UInt8](out as Data)
  }

  /// A one-page PDF of `width` x `height` points with a filled rectangle, written by hand so its bytes are the same every time (CoreGraphics stamps the date in).
  public static func makePDF(width: CGFloat, height: CGFloat) -> [UInt8] {
    let content = "0.2 0.2 0.2 rg 0 0 \(Int(width)) \(Int(height)) re f"
    let objects = [
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(Int(width)) \(Int(height))] /Contents 4 0 R /Resources << >> >>",
      "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
    ]
    var out = "%PDF-1.4\n"
    var offsets: [Int] = []
    for (i, body) in objects.enumerated() {
      offsets.append(out.utf8.count)
      out += "\(i + 1) 0 obj\n\(body)\nendobj\n"
    }
    let xref = out.utf8.count
    out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
    out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    return Array(out.utf8)
  }
}
