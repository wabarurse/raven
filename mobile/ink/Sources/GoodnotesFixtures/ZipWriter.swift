import Compression
import Foundation
import GoodnotesDecoder

/// A zip writer for the fixtures: stored or deflated entries, a central directory, CRC-32.
public struct ZipWriter {
  public struct Item {
    public var name: String
    public var data: [UInt8]
    public var deflate: Bool
  }

  public var items: [Item] = []
  public init() {}

  public mutating func add(_ name: String, _ data: [UInt8], deflate: Bool = true) { items.append(Item(name: name, data: data, deflate: deflate)) }

  public func data() -> Data {
    var out: [UInt8] = []
    var central: [UInt8] = []
    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    func le32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
    for item in items {
      var method = 0
      var packed = item.data
      if item.deflate, !item.data.isEmpty {
        var scratch = [UInt8](repeating: 0, count: item.data.count + 1024)
        let n = item.data.withUnsafeBufferPointer { src in
          scratch.withUnsafeMutableBufferPointer { dst in compression_encode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB) }
        }
        if n > 0, n < item.data.count {
          method = 8
          packed = Array(scratch[0..<n])
        }
      }
      let name = Array(item.name.utf8)
      let crc = Int(CRC32.checksum(item.data))
      let offset = out.count
      out += le32(0x0403_4B50) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0x21) + le32(crc) + le32(packed.count) + le32(item.data.count) + le16(name.count) + le16(0) + name + packed
      central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0x21) + le32(crc) + le32(packed.count) + le32(item.data.count)
        + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + name
    }
    let directoryOffset = out.count
    out += central
    out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(items.count) + le16(items.count) + le32(central.count) + le32(directoryOffset) + le16(0)
    return Data(out)
  }
}
