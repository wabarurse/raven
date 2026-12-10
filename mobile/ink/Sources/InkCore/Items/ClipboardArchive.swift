import Foundation

/// The engine's own clipboard format: what copy and cut put on the system pasteboard (as a custom type, next to a PNG for other
/// apps) and what paste reads back.
///
///     "RCLP"  u16 version  u16 flags(0)
///     varint itemCount, then per item: varint kind length, kind (UTF-8), varint data length, data (the kind's own bytes)
///     u32 CRC-32 of every byte before it
///
/// Versions: a clip with a higher version than `currentVersion` is refused with `.unsupportedVersion`, never half read (the app that
/// wrote it is newer than the one pasting); a lower one is read by the code for its version (there is only version 1). An item
/// of a kind this build does not know (an image, in a build before step 6) is skipped; a clip with nothing left to paste is an error.
public enum ClipboardArchive {
  public static let currentVersion = 1
  /// The pasteboard type (a UTI-style name, exported by the app as a type that conforms to public.data).
  public static let typeIdentifier = "com.twozero.ravenink.ink"
  static let magic = Data("RCLP".utf8)

  public enum Failure: Error, Equatable, CustomStringConvertible {
    case badMagic
    case unsupportedVersion(Int)
    case truncated
    case checksumMismatch
    case corrupt(String)
    case nothingToPaste

    public var description: String {
      switch self {
      case .badMagic: return "not an ink clip"
      case .unsupportedVersion(let v): return "clip version \(v) is newer than this app reads (\(ClipboardArchive.currentVersion))"
      case .truncated: return "the clip is cut short"
      case .checksumMismatch: return "the clip is damaged (checksum)"
      case .corrupt(let why): return "the clip is damaged (\(why))"
      case .nothingToPaste: return "the clip holds nothing this app can paste"
      }
    }
  }

  public static func encode(_ items: [ClipItem]) -> Data {
    var w = ByteWriter()
    w.bytes(magic)
    w.u16(UInt16(currentVersion))
    w.u16(0)
    w.varint(UInt64(items.count))
    for item in items {
      let kind = Data(item.kind.rawValue.utf8)
      let body = item.encoded()
      w.varint(UInt64(kind.count))
      w.bytes(kind)
      w.varint(UInt64(body.count))
      w.bytes(body)
    }
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  public static func decode(_ data: Data, registry: PageItemRegistry) throws -> [ClipItem] {
    var r = ByteReader(data)
    guard data.count >= 4, try r.bytes(4) == magic else { throw Failure.badMagic }
    let version = Int(try r.u16())
    guard version >= 1 else { throw Failure.corrupt("version \(version)") }
    guard version <= currentVersion else { throw Failure.unsupportedVersion(version) }
    _ = try r.u16()
    guard data.count >= 12 else { throw Failure.truncated }
    var trailer = ByteReader(data, offset: data.count - 4)
    guard CRC32.checksum(data.prefix(data.count - 4)) == (try trailer.u32()) else { throw Failure.checksumMismatch }
    let count = try r.count()
    var items: [ClipItem] = []
    for _ in 0..<count {
      let kindLength = try r.count()
      guard let kind = String(data: try r.bytes(kindLength), encoding: .utf8) else { throw Failure.corrupt("kind name") }
      let length = try r.count()
      guard length <= r.remaining - 4 else { throw Failure.truncated }
      let body = try r.bytes(length)
      guard let handler = registry.handler(for: PageItemKind(kind)) else { continue }
      items.append(try handler.decodeClipItem(body))
    }
    guard r.remaining == 4 else { throw Failure.corrupt("\(r.remaining - 4) stray bytes after the last item") }
    guard !items.isEmpty else { throw Failure.nothingToPaste }
    return items
  }

  /// The box that holds every item, in the page units each was copied in (the paste centres it).
  public static func bounds(of items: [ClipItem]) -> Rect? {
    var box: Rect?
    for item in items { box = box.map { $0.union(item.bounds) } ?? item.bounds }
    return box
  }
}

/// Where copies go and pastes come from: the system pasteboard in the app (`InkUI`), a plain object in tests. The archive is the
/// engine's own bytes; the image is a PNG for other apps, attached when it has been made (rendering is a frame's business, encoding
/// is slow: the archive is written first and the image follows if nothing else was copied meanwhile).
public protocol ClipboardStore: AnyObject {
  /// Ink of this engine is on the clipboard (never reads it: reading another app's pasteboard may ask the user).
  var hasInk: Bool { get }
  /// Changes with every write by anyone.
  var changeCount: Int { get }
  func readArchive() -> Data?
  /// Replaces the clipboard with the archive (and the image, if there is one now); returns the change count after.
  @discardableResult func write(archive: Data, image: Data?) -> Int
  /// Adds the image to what `write` made, if `changeCount` is still the one `write` returned.
  func attachImage(_ png: Data, ifUnchangedSince changeCount: Int)
  /// A picture is on the clipboard (copied in another app, or by this one next to its archive). Never reads it.
  var hasImage: Bool { get }
  /// The bytes of the picture on the clipboard as its app wrote them (HEIC, JPEG, PNG...), or nil. May make the system ask the user.
  func readImageData() -> Data?
}

public extension ClipboardStore {
  var hasImage: Bool { false }
  func readImageData() -> Data? { nil }
}

/// A clipboard in memory (tests, and the app when the system pasteboard is not wanted).
public final class MemoryClipboard: ClipboardStore {
  public private(set) var archive: Data?
  public private(set) var image: Data?
  public private(set) var changeCount = 0
  /// A picture another app put there (the archive stays empty).
  public var foreignImage: Data?

  public init() {}

  public var hasInk: Bool { archive != nil }
  public var hasImage: Bool { foreignImage != nil || image != nil }
  public func readImageData() -> Data? { foreignImage ?? image }
  public func readArchive() -> Data? { archive }

  @discardableResult
  public func write(archive: Data, image: Data?) -> Int {
    self.archive = archive
    self.image = image
    foreignImage = nil
    changeCount += 1
    return changeCount
  }

  public func attachImage(_ png: Data, ifUnchangedSince changeCount: Int) {
    if self.changeCount == changeCount { image = png }
  }
}
