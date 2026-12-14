import XCTest
@testable import GoodnotesDecoder
import GoodnotesFixtures

final class ZipArchiveTests: XCTestCase {
  func testReadsStoredAndDeflatedEntriesAndChecksTheirCRC() throws {
    var w = ZipWriter()
    let text = Array(String(repeating: "ink ", count: 500).utf8)
    w.add("a/deflated.txt", text)
    w.add("stored.bin", [1, 2, 3, 4], deflate: false)
    w.add("empty", [])
    let zip = try ZipArchive(data: w.data())
    XCTAssertEqual(zip.entries.map { $0.name }, ["a/deflated.txt", "stored.bin", "empty"])
    XCTAssertEqual([UInt8](try zip.data(for: "a/deflated.txt")), text)
    XCTAssertEqual([UInt8](try zip.data(for: "stored.bin")), [1, 2, 3, 4])
    XCTAssertEqual(try zip.data(for: "empty"), Data())
    XCTAssertEqual(zip.names(in: "a"), ["a/deflated.txt"])
    XCTAssertTrue(zip.contains("stored.bin"))
  }

  func testRefusesWhatIsNotAZipOrIsDamaged() throws {
    XCTAssertThrowsError(try ZipArchive(data: Data("not a zip at all, not even close".utf8))) { XCTAssertEqual($0 as? ZipArchive.Failure, .notAZip) }
    XCTAssertThrowsError(try ZipArchive(data: Data())) { XCTAssertEqual($0 as? ZipArchive.Failure, .notAZip) }
    var w = ZipWriter()
    w.add("x", [9, 9, 9, 9], deflate: false)
    var bytes = [UInt8](w.data())
    let zip = try ZipArchive(data: Data(bytes))
    XCTAssertThrowsError(try zip.data(for: "missing")) { XCTAssertEqual($0 as? ZipArchive.Failure, .missing("missing")) }
    // A flipped data byte fails the checksum.
    bytes[30 + 1] ^= 0xFF
    let damaged = try ZipArchive(data: Data(bytes))
    XCTAssertThrowsError(try damaged.data(for: "x")) { XCTAssertEqual($0 as? ZipArchive.Failure, .damaged("x")) }
  }

  func testAStatedSizeNoDeflateCanReachIsRefusedBeforeItsBufferIsMade() throws {
    var w = ZipWriter()
    w.add("x", Array(repeating: 7, count: 4000))
    var bytes = [UInt8](w.data())
    // The central directory's uncompressed size (offset 24 of its entry) set to 4 GB - 1.
    let central = bytes.count - 22 - (46 + 1)
    XCTAssertEqual(Array(bytes[central..<(central + 4)]), [0x50, 0x4B, 0x01, 0x02])
    for k in 0..<4 { bytes[central + 24 + k] = 0xFF }
    let zip = try ZipArchive(data: Data(bytes))
    XCTAssertThrowsError(try zip.data(for: "x")) { XCTAssertEqual($0 as? ZipArchive.Failure, .damaged("x")) }
  }

  func testEveryTruncationOfAFileThrowsAndNeverTraps() throws {
    var w = ZipWriter()
    w.add("index.events.pb", Array(String(repeating: "events ", count: 200).utf8))
    w.add("notes/a", Array(repeating: 3, count: 300), deflate: false)
    let whole = [UInt8](w.data())
    for n in stride(from: 0, to: whole.count, by: 7) {
      let cut = Data(whole[0..<n])
      guard let zip = try? ZipArchive(data: cut) else { continue }
      for e in zip.entries { _ = try? zip.data(for: e.name) }
    }
    // A slice of a bigger Data (start index not 0) reads the same as a copy.
    let padded = Data([0, 0, 0] + whole)
    XCTAssertEqual(try ZipArchive(data: padded.dropFirst(3)).entries.count, 2)
  }

  func testCRC32MatchesTheKnownCheckValue() {
    XCTAssertEqual(CRC32.checksum(Array("123456789".utf8)), 0xCBF4_3926)
  }
}

final class ProtoReaderTests: XCTestCase {
  func testReadsEveryWireTypeAndNestedMessages() throws {
    var w = ProtoWriter()
    w.varint(1, 300)
    w.string(2, "héllo")
    w.float(3, 1.5)
    w.double(4, -2.25)
    w.message(5) { $0.varint(1, 7); $0.string(2, "inner") }
    w.message(5) { $0.varint(1, 8) }
    let m = try ProtoMessage(w.bytes)
    XCTAssertEqual(m.varint(1), 300)
    XCTAssertEqual(m.string(2), "héllo")
    XCTAssertEqual(m.float(3), 1.5)
    XCTAssertEqual(m.double(4), -2.25)
    XCTAssertEqual(try m.messages(5).map { $0.varint(1) }, [7, 8])
    XCTAssertEqual(try m.message(5)?.string(2), "inner")
    XCTAssertEqual(m.numbers, [1, 2, 3, 4, 5])
    XCTAssertNil(m.varint(9))
    XCTAssertTrue(m.has(2))
  }

  func testLengthPrefixedFiles() throws {
    let file = ProtoWriter.delimited([[1, 2, 3], [], [4]])
    XCTAssertEqual(try ProtoMessage.delimited(file), [[1, 2, 3], [], [4]])
    XCTAssertThrowsError(try ProtoMessage.delimited([5, 1, 2])) { XCTAssertEqual($0 as? ProtoFailure, .truncated) }
  }

  func testMalformedInputThrowsInsteadOfTrapping() {
    XCTAssertThrowsError(try ProtoMessage([0x0A, 0x05, 0x01])) { XCTAssertEqual($0 as? ProtoFailure, .truncated) }
    XCTAssertThrowsError(try ProtoMessage([0x0B])) { XCTAssertEqual($0 as? ProtoFailure, .badWireType(3)) }
    XCTAssertThrowsError(try ProtoMessage(Array(repeating: 0xFF, count: 12))) { XCTAssertEqual($0 as? ProtoFailure, .badVarint) }
    XCTAssertThrowsError(try ProtoMessage([0x0D, 1, 2])) { XCTAssertEqual($0 as? ProtoFailure, .truncated) }
  }
}

final class AppleLZ4Tests: XCTestCase {
  func testRoundTripsCompressibleDataAcrossBlocks() throws {
    let data = (0..<200_000).map { UInt8(($0 / 7) % 251) }
    let packed = AppleLZ4.encode(data, blockSize: 50_000)
    XCTAssertLessThan(packed.count, data.count)
    XCTAssertEqual(Array(packed.prefix(4)), Array("bv41".utf8))
    XCTAssertEqual(Array(packed.suffix(4)), Array("bv4$".utf8))
    XCTAssertEqual(try AppleLZ4.decode(packed), data)
  }

  func testIncompressibleBlockIsStoredAndEmptyInputIsJustTheEndMark() throws {
    var seed: UInt64 = 7
    let noise = (0..<300).map { _ -> UInt8 in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: seed >> 33) }
    let packed = AppleLZ4.encode(noise)
    XCTAssertEqual(Array(packed.prefix(4)), Array("bv4-".utf8))
    XCTAssertEqual(try AppleLZ4.decode(packed), noise)
    XCTAssertEqual(try AppleLZ4.decode(AppleLZ4.encode([])), [])
  }

  func testRejectsBadMagicMissingEndTruncationAndLyingSizes() {
    XCTAssertThrowsError(try AppleLZ4.decode(Array("xxxx".utf8))) { XCTAssertEqual($0 as? AppleLZ4.Failure, .badMagic(Array("xxxx".utf8))) }
    XCTAssertThrowsError(try AppleLZ4.decode(Array("bv4-".utf8) + [1, 0, 0, 0, 9])) { XCTAssertEqual($0 as? AppleLZ4.Failure, .missingEndMark) }
    XCTAssertThrowsError(try AppleLZ4.decode(Array("bv4-".utf8) + [9, 0, 0, 0, 9])) { XCTAssertEqual($0 as? AppleLZ4.Failure, .truncated) }
    XCTAssertThrowsError(try AppleLZ4.decode([])) { XCTAssertEqual($0 as? AppleLZ4.Failure, .missingEndMark) }
    // A block that says it holds 100 bytes but decodes to fewer.
    let good = AppleLZ4.encode(Array(repeating: 5, count: 4096))
    XCTAssertEqual(Array(good.prefix(4)), Array("bv41".utf8))
    var lying = good
    lying[4] = 0xFF
    lying[5] = 0x1F
    XCTAssertThrowsError(try AppleLZ4.decode(lying)) { XCTAssertEqual($0 as? AppleLZ4.Failure, .badBlock) }
    // A size field asking for gigabytes is refused before anything is allocated.
    var huge = Array("bv41".utf8) + [0, 0, 0, 0x7F, 1, 0, 0, 0, 0] + Array("bv4$".utf8)
    huge[7] = 0x7F
    XCTAssertThrowsError(try AppleLZ4.decode(huge)) { XCTAssertEqual($0 as? AppleLZ4.Failure, .badBlock) }
  }
}

final class TplImageTests: XCTestCase {
  func testParsesAFormatAndReadsAKnownLayout() throws {
    var t = TplWriter(format: "vA(v)A(u)")
    t.u16(2); t.u16Array([0, 1, 1]); t.floatArray([1.5, -2, 0.25])
    let image = try TplImage(t.image)
    XCTAssertEqual(image.format, "vA(v)A(u)")
    var r = image.reader()
    XCTAssertEqual(try r.u16(), 2)
    XCTAssertEqual(try r.u16Array(), [0, 1, 1])
    XCTAssertEqual(try r.floatArray(), [1.5, -2, 0.25])
  }

  func testNestedStructuresAndArraysOfStructuresAreMeasuredExactly() throws {
    var t = TplWriter(format: "A(S(uu))vA(S(uuuu))")
    t.u32(2); [1, 2, 3, 4].forEach { t.u32($0) }
    t.u16(9)
    t.u32(1); [5, 6, 7, 8].forEach { t.u32($0) }
    XCTAssertNoThrow(try TplImage(t.image))
  }

  func testRejectsWhatIsNotAnExactImage() {
    var t = TplWriter(format: "vA(u)")
    t.u16(1); t.floatArray([1])
    var good = t.image
    XCTAssertNoThrow(try TplImage(good))
    XCTAssertThrowsError(try TplImage(Array(good.dropLast()))) { XCTAssertEqual(($0 as? TplImage.Failure), .sizeMismatch(stated: good.count, actual: good.count - 1)) }
    good[0] = 0x75
    XCTAssertThrowsError(try TplImage(good)) { XCTAssertEqual($0 as? TplImage.Failure, .badMagic) }
    // Data longer than the format accounts for.
    var extra = TplWriter(format: "v")
    extra.u16(1); extra.u16(2)
    XCTAssertThrowsError(try TplImage(extra.image)) { XCTAssertEqual($0 as? TplImage.Failure, .trailingBytes(2)) }
    // An array whose count is larger than the bytes there are.
    var big = TplWriter(format: "A(u)")
    big.u32(1_000_000)
    XCTAssertThrowsError(try TplImage(big.image)) { XCTAssertEqual($0 as? TplImage.Failure, .truncated) }
    for bad in ["A(", "A(u", "x", "A(u))", "S"] {
      let w = TplWriter(format: bad)
      XCTAssertThrowsError(try TplImage(w.image), bad)
    }
  }
}
