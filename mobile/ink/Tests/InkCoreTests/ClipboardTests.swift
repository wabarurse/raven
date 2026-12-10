import XCTest
@testable import InkCore

/// The clipboard archive: encode and decode, groups, the version rules, damage, kinds this build does not know.
final class ClipboardTests: XCTestCase {
  func strokes() -> [Stroke] {
    var out: [Stroke] = []
    let a = Stroke(id: StrokeID(10), color: InkColor(hex: 0x112233), nodes: StrokeChain.line(from: StrokeNode(x: 5, y: 5, r: 1), to: StrokeNode(x: 60, y: 40, r: 2.5)))
    out.append(a)
    out.append(a.piece(id: StrokeID(11), nodes: Array(a.nodes[0...2])))   // same group as a
    out.append(Stroke(id: StrokeID(12), color: InkColor(r: 1, g: 2, b: 3, a: 128), nodes: [StrokeNode(x: 9, y: 9, r: 4)]))
    return out
  }

  func testStrokesSurviveTheArchiveExactlyApartFromTheirIds() throws {
    let clip = StrokeClip(strokes: strokes())
    let data = ClipboardArchive.encode([clip])
    let back = try ClipboardArchive.decode(data, registry: .standard())
    XCTAssertEqual(back.count, 1)
    let decoded = try XCTUnwrap(back[0] as? StrokeClip)
    XCTAssertEqual(decoded.strokes.count, 3)
    for (a, b) in zip(clip.strokes, decoded.strokes) {
      XCTAssertEqual(a.nodes, b.nodes, "floats bit for bit")
      XCTAssertEqual(a.color, b.color)
    }
    XCTAssertEqual(decoded.strokes[1].group, decoded.strokes[0].group, "the pieces of one stroke stay one group")
    XCTAssertNotEqual(decoded.strokes[2].group, decoded.strokes[0].group)
    XCTAssertEqual(decoded.bounds, clip.bounds)
    XCTAssertEqual(ClipboardArchive.encode(back), data, "the same bytes again")
  }

  func testPastingKeepsGroupsAmongTheNewIdsAndMovesByTheOffset() throws {
    let store = StrokeStore()
    let page = PageID()
    let clip = StrokeClip(strokes: strokes())
    let made = try XCTUnwrap(clip.pasted(onto: page, offset: Vec2(100, 200), content: NotebookContent(strokes: store)))
    let set = try XCTUnwrap(made.result as? StrokeSet)
    XCTAssertEqual(set.strokes.count, 3)
    XCTAssertEqual(set.strokes[1].group, set.strokes[0].id, "the second piece is in the first's group, by the NEW ids")
    XCTAssertEqual(set.strokes[2].group, set.strokes[2].id)
    XCTAssertEqual(Double(set.strokes[0].nodes[0].x), 105, accuracy: 1e-4)
    XCTAssertEqual(Double(set.strokes[0].nodes[0].y), 205, accuracy: 1e-4)
    XCTAssertEqual(set.bounds.minX, clip.bounds.minX + 100, accuracy: 1e-9)
    // Pasting twice makes two different sets of ids.
    let again = try XCTUnwrap(clip.pasted(onto: page, offset: .zero, content: NotebookContent(strokes: store))).result as? StrokeSet
    XCTAssertTrue(Set(set.ids).isDisjoint(with: again?.ids ?? []))
  }

  func testVersionsAndDamage() throws {
    let good = ClipboardArchive.encode([StrokeClip(strokes: strokes())])
    // A newer version is refused, not half read.
    var newer = good
    newer[4] = 2
    newer.replaceSubrange((newer.count - 4)..<newer.count, with: withUnsafeBytes(of: CRC32.checksum(newer.prefix(newer.count - 4)).littleEndian) { Data($0) })
    XCTAssertThrowsError(try ClipboardArchive.decode(newer, registry: .standard())) { XCTAssertEqual($0 as? ClipboardArchive.Failure, .unsupportedVersion(2)) }
    // Not ours.
    XCTAssertThrowsError(try ClipboardArchive.decode(Data("hello world, not a clip".utf8), registry: .standard())) { XCTAssertEqual($0 as? ClipboardArchive.Failure, .badMagic) }
    // A flipped byte fails the checksum.
    var damaged = good
    damaged[damaged.count / 2] ^= 0x55
    XCTAssertThrowsError(try ClipboardArchive.decode(damaged, registry: .standard())) { XCTAssertEqual($0 as? ClipboardArchive.Failure, .checksumMismatch) }
    // Cut short.
    XCTAssertThrowsError(try ClipboardArchive.decode(good.prefix(good.count - 9), registry: .standard()))
    XCTAssertThrowsError(try ClipboardArchive.decode(Data(), registry: .standard()))
  }

  func testAnItemOfAnUnknownKindIsSkippedAndAClipOfOnlyThoseCannotBePasted() throws {
    struct Mystery: ClipItem {
      let kind = PageItemKind("image")
      let bounds = Rect(x: 0, y: 0, width: 10, height: 10)
      func encoded() -> Data { Data([1, 2, 3]) }
      func pasted(onto page: PageID, offset: Vec2, content: PageContent) -> Relocation? { nil }
    }
    let both = ClipboardArchive.encode([Mystery(), StrokeClip(strokes: strokes())])
    let items = try ClipboardArchive.decode(both, registry: .standard())
    XCTAssertEqual(items.map { $0.kind }, [.strokes], "an image from a newer build is skipped, the strokes are pasted")
    let only = ClipboardArchive.encode([Mystery()])
    XCTAssertThrowsError(try ClipboardArchive.decode(only, registry: .standard())) { XCTAssertEqual($0 as? ClipboardArchive.Failure, .nothingToPaste) }
  }

  func testTheMemoryClipboardKeepsTheImageOnlyIfNothingWasCopiedMeanwhile() {
    let board = MemoryClipboard()
    XCTAssertFalse(board.hasInk)
    let first = board.write(archive: Data([1]), image: nil)
    board.attachImage(Data([9]), ifUnchangedSince: first)
    XCTAssertEqual(board.image, Data([9]))
    let second = board.write(archive: Data([2]), image: nil)
    board.write(archive: Data([3]), image: nil)
    board.attachImage(Data([8]), ifUnchangedSince: second)
    XCTAssertNil(board.image, "a later copy keeps its own (absent) image")
  }
}
