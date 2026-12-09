import Foundation

/// Little-endian byte writer for the notebook file: fixed-size numbers, LEB128 varints, raw columns.
struct ByteWriter {
  private(set) var data = Data()

  mutating func u8(_ v: UInt8) { data.append(v) }
  mutating func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
  mutating func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
  mutating func u64(_ v: UInt64) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
  mutating func f32(_ v: Float) { u32(v.bitPattern) }
  mutating func f64(_ v: Double) { u64(v.bitPattern) }
  mutating func bytes(_ d: Data) { data.append(d) }

  /// Unsigned LEB128: 7 bits per byte, high bit set while more follow.
  mutating func varint(_ value: UInt64) {
    var v = value
    while v >= 0x80 {
      data.append(UInt8(v & 0x7F) | 0x80)
      v >>= 7
    }
    data.append(UInt8(v))
  }

  /// Signed values as zigzag varints (small magnitudes stay small).
  mutating func signedVarint(_ value: Int64) {
    varint(UInt64(bitPattern: (value << 1) ^ (value >> 63)))
  }
}

/// The matching reader. Every read checks the bounds and throws `.truncated` instead of trapping,
/// so a damaged file is an error, never a crash.
struct ByteReader {
  let data: Data
  private(set) var offset: Int

  init(_ data: Data, offset: Int = 0) {
    self.data = data
    self.offset = offset
  }

  var remaining: Int { data.count - offset }

  private mutating func take(_ n: Int) throws -> Data {
    guard n >= 0, remaining >= n else { throw NotebookArchive.Failure.truncated }
    let slice = data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + n))
    offset += n
    return slice
  }

  mutating func u8() throws -> UInt8 { try take(1)[0] }
  mutating func u16() throws -> UInt16 { try take(2).withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self)) } }
  mutating func u32() throws -> UInt32 { try take(4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) } }
  mutating func u64() throws -> UInt64 { try take(8).withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) } }
  mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
  mutating func f64() throws -> Double { Double(bitPattern: try u64()) }
  mutating func bytes(_ n: Int) throws -> Data { try take(n) }

  mutating func varint() throws -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    while true {
      let byte = try u8()
      guard shift < 64 else { throw NotebookArchive.Failure.corrupt("varint too long") }
      result |= UInt64(byte & 0x7F) << shift
      if byte & 0x80 == 0 { return result }
      shift += 7
    }
  }

  mutating func signedVarint() throws -> Int64 {
    let z = try varint()
    return Int64(bitPattern: z >> 1) ^ -Int64(bitPattern: z & 1)
  }

  /// A varint that is a count or length: refuses values that cannot fit in the bytes left, so a
  /// corrupt file cannot make the reader allocate gigabytes.
  mutating func count(maximumPerRemainingByte: Int = 8) throws -> Int {
    let v = try varint()
    guard v <= UInt64(remaining) * UInt64(maximumPerRemainingByte) + 1 else { throw NotebookArchive.Failure.corrupt("count \(v) is larger than the file") }
    return Int(v)
  }
}

/// CRC-32 (IEEE), table-driven: the file's integrity check.
enum CRC32 {
  private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
    var c = UInt32(i)
    for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    return c
  }

  static func checksum(_ data: Data) -> UInt32 {
    var c: UInt32 = 0xFFFF_FFFF
    for byte in data { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
    return c ^ 0xFFFF_FFFF
  }
}
