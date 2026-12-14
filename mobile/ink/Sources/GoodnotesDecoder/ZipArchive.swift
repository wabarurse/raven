import Compression
import Foundation

/// A read-only ZIP archive held in memory: the central directory is parsed once, every entry is inflated on request and checked against its CRC-32.
/// Only what a `.goodnotes` file uses is supported (stored and deflate, no encryption, no ZIP64): anything else throws `unsupported`.
public struct ZipArchive {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case notAZip
    case truncated
    case unsupported(String)
    case missing(String)
    case damaged(String)

    public var description: String {
      switch self {
      case .notAZip: return "not a zip file"
      case .truncated: return "the zip file is cut short"
      case .unsupported(let what): return "unsupported zip feature: \(what)"
      case .missing(let name): return "no entry \(name) in the zip file"
      case .damaged(let name): return "the zip entry \(name) is damaged"
      }
    }
  }

  public struct Entry: Equatable {
    public let name: String
    let method: UInt16
    let crc: UInt32
    let compressedSize: Int
    let uncompressedSize: Int
    let localOffset: Int

    public var size: Int { uncompressedSize }
    public var isDirectory: Bool { name.hasSuffix("/") }
  }

  /// The file as given: memory-mapped when read from a URL, so a large notebook is not copied into memory whole (only the entries read are touched).
  private let bytes: Data
  public let entries: [Entry]
  private let index: [String: Entry]

  public init(contentsOf url: URL) throws {
    try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
  }

  public init(data: Data) throws {
    // Indexes below count from 0; a slice of another Data does not.
    let bytes = data.startIndex == 0 ? data : Data(data)
    self.bytes = bytes
    guard bytes.count >= 22 else { throw Failure.notAZip }
    // The end-of-central-directory record: the last 22 bytes unless a comment follows (search back at most the comment's maximum).
    var eocd = -1
    var i = bytes.count - 22
    let stop = max(0, bytes.count - 22 - 65_535)
    while i >= stop {
      if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
      i -= 1
    }
    guard eocd >= 0 else { throw Failure.notAZip }
    let count = Int(Self.u16(bytes, eocd + 10))
    let directorySize = Int(Self.u32(bytes, eocd + 12))
    let directoryOffset = Int(Self.u32(bytes, eocd + 16))
    if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF { throw Failure.unsupported("ZIP64") }
    guard directoryOffset + directorySize <= bytes.count else { throw Failure.truncated }
    var entries: [Entry] = []
    var p = directoryOffset
    for _ in 0..<count {
      guard p + 46 <= bytes.count, Self.u32(bytes, p) == 0x0201_4B50 else { throw Failure.truncated }
      let flags = Self.u16(bytes, p + 8)
      let method = Self.u16(bytes, p + 10)
      let crc = Self.u32(bytes, p + 16)
      let csize = Int(Self.u32(bytes, p + 20))
      let usize = Int(Self.u32(bytes, p + 24))
      let nameLength = Int(Self.u16(bytes, p + 28))
      let extraLength = Int(Self.u16(bytes, p + 30))
      let commentLength = Int(Self.u16(bytes, p + 32))
      let offset = Int(Self.u32(bytes, p + 42))
      guard p + 46 + nameLength <= bytes.count else { throw Failure.truncated }
      if flags & 1 != 0 { throw Failure.unsupported("encryption") }
      let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
      entries.append(Entry(name: name, method: method, crc: crc, compressedSize: csize, uncompressedSize: usize, localOffset: offset))
      p += 46 + nameLength + extraLength + commentLength
    }
    self.entries = entries
    index = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
  }

  public func contains(_ name: String) -> Bool { index[name] != nil }

  /// The names of the entries under `directory/` (one level), in archive order.
  public func names(in directory: String) -> [String] {
    let prefix = directory.hasSuffix("/") ? directory : directory + "/"
    return entries.filter { !$0.isDirectory && $0.name.hasPrefix(prefix) }.map { $0.name }
  }

  public func data(for name: String) throws -> Data {
    guard let entry = index[name] else { throw Failure.missing(name) }
    let p = entry.localOffset
    guard p + 30 <= bytes.count, Self.u32(bytes, p) == 0x0403_4B50 else { throw Failure.truncated }
    let start = p + 30 + Int(Self.u16(bytes, p + 26)) + Int(Self.u16(bytes, p + 28))
    guard start + entry.compressedSize <= bytes.count else { throw Failure.truncated }
    let packed = bytes[start..<(start + entry.compressedSize)]
    let out: [UInt8]
    switch entry.method {
    case 0:
      out = Array(packed)
    case 8:
      // DEFLATE shrinks by at most about 1032:1: a larger stated size is a damaged (or hostile) header, refused before its buffer is allocated.
      guard entry.uncompressedSize <= entry.compressedSize * 1032 + 1024 else { throw Failure.damaged(name) }
      guard let inflated = Self.inflate(packed, expected: entry.uncompressedSize) else { throw Failure.damaged(name) }
      out = inflated
    default:
      throw Failure.unsupported("compression method \(entry.method)")
    }
    guard out.count == entry.uncompressedSize, CRC32.checksum(out) == entry.crc else { throw Failure.damaged(name) }
    return Data(out)
  }

  /// Raw DEFLATE (what a zip holds) is Apple's COMPRESSION_ZLIB.
  static func inflate(_ packed: Data, expected: Int) -> [UInt8]? {
    if expected == 0 { return [] }
    if packed.isEmpty { return nil }
    var out = [UInt8](repeating: 0, count: expected)
    let written = packed.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
      out.withUnsafeMutableBufferPointer { dst in
        compression_decode_buffer(dst.baseAddress!, expected, src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
      }
    }
    return written == expected ? out : nil
  }

  static func u16(_ b: Data, _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
  static func u32(_ b: Data, _ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
}

/// CRC-32 (IEEE, as zip uses it).
public enum CRC32 {
  private static let table: [UInt32] = (0..<256).map { n in
    var c = UInt32(n)
    for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    return c
  }

  public static func checksum<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
    var c: UInt32 = 0xFFFF_FFFF
    for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    return c ^ 0xFFFF_FFFF
  }
}
