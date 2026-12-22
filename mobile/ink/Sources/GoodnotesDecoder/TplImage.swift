import Foundation

/// Goodnotes' "tpl" image: a self-describing little-endian record. `tpl\0`, u32 total size (the whole image), a NUL-terminated format string, the data.
///
///     format  = element*          element = 'v' (u16) | 'u' (u32) | 'f' (f32) | 'd' (f64) | 'b' (u8)
///                                         | 'A(' element* ')'   an array: u32 count, then that many of the inner sequence
///                                         | 'S(' element* ')'   a structure: the inner sequence once
///
/// Floats of a stroke are stored as 'u' words (bit patterns), so the format alone does not tell a float array from an integer one: the reader of a known
/// layout (`StrokeLayout`) says which. `TplImage` never guesses; it checks that the format is well formed and the data ends exactly at the stated size.
public struct TplImage {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case badMagic
    case truncated
    case badFormat(String)
    case sizeMismatch(stated: Int, actual: Int)
    case trailingBytes(Int)

    public var description: String {
      switch self {
      case .badMagic: return "not a tpl image"
      case .truncated: return "the tpl image is cut short"
      case .badFormat(let f): return "malformed tpl format \(f)"
      case .sizeMismatch(let s, let a): return "tpl image says \(s) bytes but holds \(a)"
      case .trailingBytes(let n): return "the tpl data ends \(n) bytes before the image does"
      }
    }
  }

  indirect enum Node: Equatable {
    case scalar(Character)
    case array([Node])
    case structure([Node])
  }

  public let format: String
  let nodes: [Node]
  let bytes: [UInt8]
  /// Where the data starts (after the format's NUL).
  let dataStart: Int

  public init(_ bytes: [UInt8]) throws {
    guard bytes.count >= 9, bytes[0] == 0x74, bytes[1] == 0x70, bytes[2] == 0x6C, bytes[3] == 0 else { throw Failure.badMagic }
    let stated = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
    guard stated == bytes.count else { throw Failure.sizeMismatch(stated: stated, actual: bytes.count) }
    guard let end = bytes[8...].firstIndex(of: 0) else { throw Failure.truncated }
    format = String(decoding: bytes[8..<end], as: UTF8.self)
    nodes = try Self.parseFormat(format)
    self.bytes = bytes
    dataStart = end + 1
    let used = try Self.skip(nodes, in: bytes, at: dataStart)
    guard used == bytes.count else { throw Failure.trailingBytes(bytes.count - used) }
  }

  static func parseFormat(_ format: String) throws -> [Node] {
    let chars = Array(format)
    var i = 0
    func sequence(depth: Int) throws -> [Node] {
      var out: [Node] = []
      while i < chars.count, chars[i] != ")" {
        let c = chars[i]
        switch c {
        case "A", "S":
          guard i + 1 < chars.count, chars[i + 1] == "(", depth < 8 else { throw Failure.badFormat(format) }
          i += 2
          let inner = try sequence(depth: depth + 1)
          guard i < chars.count, chars[i] == ")" else { throw Failure.badFormat(format) }
          i += 1
          out.append(c == "A" ? .array(inner) : .structure(inner))
        case "v", "u", "f", "d", "b":
          out.append(.scalar(c))
          i += 1
        default:
          throw Failure.badFormat(format)
        }
      }
      return out
    }
    let result = try sequence(depth: 0)
    guard i == chars.count else { throw Failure.badFormat(format) }
    return result
  }

  static func width(of c: Character) -> Int {
    switch c {
    case "v": return 2
    case "u", "f": return 4
    case "d": return 8
    default: return 1
    }
  }

  /// The offset after the data of `nodes` read from `start` (validates every count against the bytes there are).
  static func skip(_ nodes: [Node], in bytes: [UInt8], at start: Int) throws -> Int {
    var p = start
    for node in nodes {
      switch node {
      case .scalar(let c):
        p += width(of: c)
        guard p <= bytes.count else { throw Failure.truncated }
      case .structure(let inner):
        p = try skip(inner, in: bytes, at: p)
      case .array(let inner):
        guard p + 4 <= bytes.count else { throw Failure.truncated }
        let n = Int(bytes[p]) | Int(bytes[p + 1]) << 8 | Int(bytes[p + 2]) << 16 | Int(bytes[p + 3]) << 24
        p += 4
        if let fixed = fixedWidth(inner) {
          guard n <= (bytes.count - p) / max(fixed, 1) else { throw Failure.truncated }
          p += n * fixed
        } else {
          for _ in 0..<n { p = try skip(inner, in: bytes, at: p) }
        }
      }
    }
    return p
  }

  static func fixedWidth(_ nodes: [Node]) -> Int? {
    var total = 0
    for node in nodes {
      switch node {
      case .scalar(let c): total += width(of: c)
      case .structure(let inner):
        guard let w = fixedWidth(inner) else { return nil }
        total += w
      case .array: return nil
      }
    }
    return total
  }

  // MARK: Sequential reading of a known layout

  /// A cursor over the data, for a reader that knows the layout. Throws on reading past the end.
  public struct Reader {
    let bytes: [UInt8]
    public private(set) var offset: Int

    init(_ image: TplImage) {
      bytes = image.bytes
      offset = image.dataStart
    }

    public mutating func u16() throws -> UInt16 {
      guard offset + 2 <= bytes.count else { throw Failure.truncated }
      defer { offset += 2 }
      return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    public mutating func u32() throws -> UInt32 {
      guard offset + 4 <= bytes.count else { throw Failure.truncated }
      defer { offset += 4 }
      return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    public mutating func f32() throws -> Float { Float(bitPattern: try u32()) }

    /// An array's count, then its u16 elements.
    public mutating func u16Array() throws -> [UInt16] {
      let n = Int(try u32())
      guard n <= (bytes.count - offset) / 2 else { throw Failure.truncated }
      return try (0..<n).map { _ in try u16() }
    }

    /// An array's count, then its u32 elements read as floats.
    public mutating func floatArray() throws -> [Float] {
      let n = Int(try u32())
      guard n <= (bytes.count - offset) / 4 else { throw Failure.truncated }
      return try (0..<n).map { _ in try f32() }
    }

    /// An array of structures of `width` u32 words each, read as floats: the count (of structures), then that many times `width` floats.
    public mutating func floatStructArray(width: Int) throws -> [Float] {
      let n = Int(try u32())
      guard width > 0, n <= (bytes.count - offset) / (4 * width) else { throw Failure.truncated }
      return try (0..<(n * width)).map { _ in try f32() }
    }

    /// Skips one array of u16 / u32 elements without building it.
    public mutating func skipArray(elementWidth: Int) throws {
      let n = Int(try u32())
      guard n <= (bytes.count - offset) / elementWidth else { throw Failure.truncated }
      offset += n * elementWidth
    }
  }

  public func reader() -> Reader { Reader(self) }
}
