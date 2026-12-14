import Compression
import Foundation

/// Apple's LZ4 framing (`compression_lz4`, what Goodnotes stores its payloads in): blocks `bv41` (u32 uncompressed size, u32 compressed size, an LZ4 block),
/// `bv4-` (u32 size, the bytes as they are) and the end mark `bv4$`. The LZ4 block itself is decoded by the Compression framework (COMPRESSION_LZ4_RAW).
public enum AppleLZ4 {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case badMagic([UInt8])
    case truncated
    case badBlock
    case missingEndMark

    public var description: String {
      switch self {
      case .badMagic(let m): return "unknown LZ4 block magic \(m)"
      case .truncated: return "LZ4 data is cut short"
      case .badBlock: return "an LZ4 block does not decode to its stated size"
      case .missingEndMark: return "LZ4 data has no end mark"
      }
    }
  }

  /// Largest single block or total the decoder accepts: a guard against a damaged size field asking for gigabytes.
  public static let maximumSize = 256 << 20

  public static func decode(_ input: [UInt8]) throws -> [UInt8] {
    var out: [UInt8] = []
    var i = 0
    while true {
      guard i + 4 <= input.count else { throw Failure.missingEndMark }
      let magic = Array(input[i..<(i + 4)])
      i += 4
      switch String(decoding: magic, as: UTF8.self) {
      case "bv4$":
        return out
      case "bv41":
        guard i + 8 <= input.count else { throw Failure.truncated }
        let raw = Int(u32(input, i)), packed = Int(u32(input, i + 4))
        i += 8
        guard raw <= maximumSize, out.count + raw <= maximumSize else { throw Failure.badBlock }
        guard i + packed <= input.count else { throw Failure.truncated }
        out += try block(input[i..<(i + packed)], rawSize: raw)
        i += packed
      case "bv4-":
        guard i + 4 <= input.count else { throw Failure.truncated }
        let n = Int(u32(input, i))
        i += 4
        guard i + n <= input.count else { throw Failure.truncated }
        out += input[i..<(i + n)]
        i += n
      default:
        throw Failure.badMagic(magic)
      }
    }
  }

  static func block(_ packed: ArraySlice<UInt8>, rawSize: Int) throws -> [UInt8] {
    if rawSize == 0 { return [] }
    var out = [UInt8](repeating: 0, count: rawSize)
    let n = packed.withUnsafeBufferPointer { src in
      out.withUnsafeMutableBufferPointer { dst in
        compression_decode_buffer(dst.baseAddress!, rawSize, src.baseAddress!, src.count, nil, COMPRESSION_LZ4_RAW)
      }
    }
    guard n == rawSize else { throw Failure.badBlock }
    return out
  }

  private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }

  // MARK: Encoding (the fixtures of the tests; the importer never writes LZ4)

  /// One `bv41` block per `blockSize` bytes of `input` (a block that LZ4 cannot shrink is stored as `bv4-`), then `bv4$`.
  public static func encode(_ input: [UInt8], blockSize: Int = 1 << 16) -> [UInt8] {
    var out: [UInt8] = []
    var i = 0
    while i < input.count {
      let chunk = Array(input[i..<min(i + blockSize, input.count)])
      var scratch = [UInt8](repeating: 0, count: chunk.count + chunk.count / 255 + 64)
      let n = chunk.withUnsafeBufferPointer { src in
        scratch.withUnsafeMutableBufferPointer { dst in
          compression_encode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_LZ4_RAW)
        }
      }
      if n > 0, n < chunk.count {
        out += Array("bv41".utf8) + le32(chunk.count) + le32(n) + scratch[0..<n]
      } else {
        out += Array("bv4-".utf8) + le32(chunk.count) + chunk
      }
      i += chunk.count
    }
    return out + Array("bv4$".utf8)
  }

  private static func le32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
}
