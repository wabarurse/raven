import Foundation
import simd

/// Strokes that are selected together: the stroke kind of page item. Holds the strokes themselves (values, in z-order, bottom first),
/// so the selection layer, the clipboard and the commands need not look anything up.
public final class StrokeSet: PageItemSet {
  public let kind = PageItemKind.strokes
  public let page: PageID
  /// Bottom first, as on the page.
  public let strokes: [Stroke]
  public let ids: Set<StrokeID>
  public let bounds: Rect
  /// Instances the set draws (its segments).
  public let segmentCount: Int

  public init(page: PageID, strokes: [Stroke], bounds: Rect? = nil) {
    self.page = page
    self.strokes = strokes
    ids = Set(strokes.map { $0.id })
    self.bounds = bounds ?? Self.bounds(of: strokes)
    segmentCount = strokes.reduce(0) { $0 + $1.segmentCount }
  }

  public var count: Int { strokes.count }
  public var rawIDs: Set<UInt64> { Set(ids.map { $0.raw }) }

  /// The thinnest radius of any node (for the resize floor), found once.
  private lazy var thinnestRadius: Double = strokes.reduce(Double.infinity) { low, stroke in stroke.nodes.reduce(low) { min($0, Double($1.r)) } }

  /// A resize may not take the box below `SelectionGesture.minimumBoxSide` on its longer side, nor the thinnest stroke below
  /// `SelectionGesture.minimumRadius` (a set that is already smaller than either cannot shrink further at all).
  public var smallestScale: Double {
    let side = max(bounds.width, bounds.height)
    var floor = side > 0 ? SelectionGesture.minimumBoxSide / side : 0
    if thinnestRadius.isFinite, thinnestRadius > 0 { floor = max(floor, SelectionGesture.minimumRadius / thinnestRadius) }
    return min(floor, 1)
  }

  public static func bounds(of strokes: [Stroke]) -> Rect {
    var box: Rect?
    for stroke in strokes { if let b = stroke.bounds { box = box.map { $0.union(b) } ?? b } }
    return box ?? Rect(origin: .zero, size: .zero)
  }

  // MARK: PageItemSet

  public func relocated(by t: Similarity2D, onto target: PageID, content: PageContent) -> Relocation? {
    let store = content.strokes
    guard !strokes.isEmpty else { return nil }
    store.ensureLoaded(page)
    store.ensureLoaded(target)
    guard let source = store.strokes(on: page) else { return nil }
    let moved = strokes.map { $0.transformed(by: t) }
    var steps: [StrokeEditCommand.Step] = []
    if target == page {
      // One edit: the originals out where they are, their moved versions in on top.
      var changes = source.removeEdit(ids).changes
      changes.append(.init(index: source.count, removed: [], inserted: moved))
      steps.append(.init(page: page, edit: StrokeEdit(changes: changes)))
    } else {
      steps.append(.init(page: page, edit: source.removeEdit(ids)))
      steps.append(.init(page: target, edit: StrokeEdit(changes: [.init(index: store.strokeCount(on: target), removed: [], inserted: moved)])))
    }
    let box = t.angle == 0 ? t.bounds(of: bounds) : StrokeSet.bounds(of: moved)
    return Relocation(command: TransformCommand(name: "move", steps: steps), result: StrokeSet(page: target, strokes: moved, bounds: box))
  }

  public func removal(content: PageContent) -> Command? {
    let store = content.strokes
    store.ensureLoaded(page)
    guard let source = store.strokes(on: page) else { return nil }
    let edit = source.removeEdit(ids)
    guard !edit.isEmpty else { return nil }
    return DeleteCommand(name: "delete", steps: [.init(page: page, edit: edit)])
  }

  public func clipItem() -> ClipItem { StrokeClip(strokes: strokes, bounds: bounds) }
}

/// Strokes off the page: what a copy keeps.
///
/// Archive (version 1, little-endian): u8 version, varint count, then per stroke u32 colour, varint node count, varint group (the
/// index of the first stroke in this clip of the same group: the pieces of one cut stroke stay one group), then the nodes' x, y
/// and radius as f32 columns over all strokes. Ids are not kept: a paste makes new ones.
public struct StrokeClip: ClipItem {
  public static let currentVersion: UInt8 = 1
  public let kind = PageItemKind.strokes
  public let strokes: [Stroke]
  public let bounds: Rect

  public init(strokes: [Stroke], bounds: Rect? = nil) {
    self.strokes = strokes
    self.bounds = bounds ?? StrokeSet.bounds(of: strokes)
  }

  public func encoded() -> Data {
    var w = ByteWriter()
    w.u8(Self.currentVersion)
    w.varint(UInt64(strokes.count))
    var firstOfGroup: [StrokeID: Int] = [:]
    for (i, s) in strokes.enumerated() {
      w.u32(s.color.packed)
      w.varint(UInt64(s.nodes.count))
      let first = firstOfGroup[s.group] ?? i
      firstOfGroup[s.group] = first
      w.varint(UInt64(first))
    }
    for s in strokes { for n in s.nodes { w.f32(n.x) } }
    for s in strokes { for n in s.nodes { w.f32(n.y) } }
    for s in strokes { for n in s.nodes { w.f32(n.r) } }
    return w.data
  }

  public static func decode(_ data: Data) throws -> StrokeClip {
    var r = ByteReader(data)
    let version = try r.u8()
    guard version >= 1 else { throw ClipboardArchive.Failure.corrupt("stroke clip version \(version)") }
    guard version <= currentVersion else { throw ClipboardArchive.Failure.unsupportedVersion(Int(version)) }
    let n = try r.count()
    var colours: [InkColor] = [], counts: [Int] = [], groups: [Int] = []
    var total = 0
    for i in 0..<n {
      colours.append(InkColor(packed: try r.u32()))
      let c = try r.count()
      counts.append(c)
      total += c
      let g = Int(try r.varint())
      guard g <= i else { throw ClipboardArchive.Failure.corrupt("stroke group") }
      groups.append(g)
    }
    guard r.remaining >= total * 12 else { throw ClipboardArchive.Failure.truncated }
    var xs: [Float] = [], ys: [Float] = [], rs: [Float] = []
    for _ in 0..<total { xs.append(try r.f32()) }
    for _ in 0..<total { ys.append(try r.f32()) }
    for _ in 0..<total { rs.append(try r.f32()) }
    // Ids here are positions; a paste replaces them (and keeps the groups, by position).
    var strokes: [Stroke] = []
    var at = 0
    for i in 0..<n {
      let nodes = (at..<(at + counts[i])).map { StrokeNode(x: xs[$0], y: ys[$0], r: rs[$0]) }
      at += counts[i]
      strokes.append(Stroke(id: StrokeID(UInt64(i)), color: colours[i], nodes: nodes, group: StrokeID(UInt64(groups[i]))))
    }
    return StrokeClip(strokes: strokes)
  }

  public func pasted(onto page: PageID, offset: Vec2, content: PageContent) -> Relocation? {
    let store = content.strokes
    guard !strokes.isEmpty else { return nil }
    store.ensureLoaded(page)
    let move = Similarity2D.translation(offset)
    var made: [Stroke] = []
    made.reserveCapacity(strokes.count)
    for s in strokes { made.append(Stroke(id: store.makeStrokeID(), color: s.color, nodes: s.nodes, group: nil).transformed(by: move)) }
    // The pieces of one stroke stay one group: each stroke takes the new id of the first stroke of its old group.
    var groupOf: [StrokeID: StrokeID] = [:]
    for (old, new) in zip(strokes, made) where groupOf[old.group] == nil { groupOf[old.group] = new.id }
    made = zip(strokes, made).map { Stroke(id: $1.id, color: $1.color, nodes: $1.nodes, group: groupOf[$0.group]) }
    let edit = StrokeEdit(changes: [.init(index: store.strokeCount(on: page), removed: [], inserted: made)])
    let box = Similarity2D.translation(offset).bounds(of: bounds)
    return Relocation(command: PasteCommand(name: "paste", steps: [.init(page: page, edit: edit)]), result: StrokeSet(page: page, strokes: made, bounds: box))
  }
}

/// The stroke kind's handler: the loop and the tap find strokes through the page's spatial grid.
public struct StrokeItemHandler: PageItemHandler {
  public let kind = PageItemKind.strokes
  public let zRank = ZRank.strokes
  public init() {}

  public func items(inside mask: LassoMask, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet? {
    let store = content.strokes
    store.ensureLoaded(page)
    guard let strokes = store.strokes(on: page) else { return nil }
    let picked = StrokeSelector.strokes(in: strokes, pageSize: pageSize, mask: mask)
    return picked.isEmpty ? nil : StrokeSet(page: page, strokes: picked)
  }

  public func item(at point: Vec2, reach: Double, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet? {
    let store = content.strokes
    store.ensureLoaded(page)
    guard let strokes = store.strokes(on: page), let hit = StrokeSelector.stroke(at: point, reach: reach, in: strokes, pageSize: pageSize) else { return nil }
    return StrokeSet(page: page, strokes: [hit])
  }

  public func decodeClipItem(_ data: Data) throws -> ClipItem { try StrokeClip.decode(data) }
}
