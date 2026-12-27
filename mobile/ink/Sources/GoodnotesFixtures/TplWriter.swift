import Foundation

/// Builds tpl images for the fixtures: `tpl\0`, total size, format, data.
public struct TplWriter {
  public let format: String
  public private(set) var data: [UInt8] = []

  public init(format: String) { self.format = format }

  public mutating func u16(_ v: UInt16) { data += [UInt8(v & 0xFF), UInt8(v >> 8)] }
  public mutating func u32(_ v: UInt32) { data += (0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xFF) } }
  public mutating func f32(_ f: Float) { u32(f.bitPattern) }
  public mutating func u16Array(_ a: [UInt16]) { u32(UInt32(a.count)); a.forEach { u16($0) } }
  public mutating func floatArray(_ a: [Float]) { u32(UInt32(a.count)); a.forEach { f32($0) } }
  /// An array of structures of `width` floats each: the count of structures, then the floats.
  public mutating func floatStructArray(width: Int, _ a: [Float]) { u32(UInt32(a.count / width)); a.forEach { f32($0) } }
  public mutating func emptyArrays(_ n: Int) { for _ in 0..<n { u32(0) } }

  public var image: [UInt8] {
    let head = Array("tpl".utf8) + [0]
    let body = Array(format.utf8) + [0] + data
    let total = head.count + 4 + body.count
    return head + (0..<4).map { UInt8((total >> (8 * $0)) & 0xFF) } + body
  }
}
