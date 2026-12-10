import Foundation

/// What kind of thing a page item is. Strokes today; an image is the next kind (step 6) and joins by adding a handler, a set and a
/// clip item for it, not by changing the lasso.
public struct PageItemKind: Hashable, ExpressibleByStringLiteral, CustomStringConvertible {
  public let rawValue: String
  public init(_ rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { rawValue = value }
  public var description: String { rawValue }

  public static let strokes: PageItemKind = "strokes"
}

/// Where a kind of item lies in a page's z-order: the higher a rank, the nearer the viewer. A tap asks the kinds from the top down,
/// a loop's sets are listed from the bottom up, and the renderer draws the layers in this order, so the order never depends on the
/// order the kinds were registered in. Images lie under the ink ("strokes can exist on top of it"); a kind between them takes a rank
/// between.
public struct ZRank: Comparable, Hashable, ExpressibleByIntegerLiteral {
  public let value: Int
  public init(_ value: Int) { self.value = value }
  public init(integerLiteral value: Int) { self.value = value }
  public static func < (a: ZRank, b: ZRank) -> Bool { a.value < b.value }

  public static let images: ZRank = 100
  public static let strokes: ZRank = 200
}

/// The result of moving a set: the undoable change (not yet applied) and the set as it is afterwards.
public struct Relocation {
  public let command: Command
  public let result: PageItemSet

  public init(command: Command, result: PageItemSet) {
    self.command = command
    self.result = result
  }
}

/// Several things of one kind on one page, which a selection holds and acts on: the selection, hit-testing, transform, clipboard and
/// screenshot all work on this protocol and never on strokes. A set is immutable once made: moving it makes another one
/// (`relocated`), which is what the selection becomes after the drop.
///
/// To add images: an `ImageItemSet` (page-local bounds from the image's frame), an `ImageItemHandler` registered in the
/// `PageItemRegistry`, an `ImageClipItem`, and a renderer for the selection layer; nothing in the lasso tool, the selection, the
/// controller, the commands or the clipboard archive changes.
public protocol PageItemSet: AnyObject {
  var kind: PageItemKind { get }
  var page: PageID { get }
  var count: Int { get }
  /// The ids of the items (what the lift hides from the page, per kind: the kind's layer reads the same raw numbers back).
  var rawIDs: Set<UInt64> { get }
  /// Everything the set draws, in page units of its page.
  var bounds: Rect { get }
  /// The smallest factor (at most 1) a resize may scale the set by from where it is now: below it the set would shrink past what the
  /// numbers can carry (a box of a fraction of a unit, a stroke radius of a millionth) and come back different when grown again.
  var smallestScale: Double { get }
  /// The set moved by `t` onto `target` (a page of the notebook; the same page when it did not leave it): the command that does it
  /// and takes it back exactly (ids, order), and the set afterwards. The moved set is on top of everything on its page.
  func relocated(by t: Similarity2D, onto target: PageID, content: PageContent) -> Relocation?
  /// A command that takes the set off the page (and puts it back exactly on undo).
  func removal(content: PageContent) -> Command?
  /// What the clipboard keeps of the set.
  func clipItem() -> ClipItem
}

/// A copy of a set that lives off the page: on the clipboard, or between a copy and its paste. Value-like: pasting it any number of times
/// makes that many new sets.
public protocol ClipItem {
  var kind: PageItemKind { get }
  /// Page units of the page it was copied from.
  var bounds: Rect { get }
  /// Bytes for the clipboard archive (the format of each kind is its own, versioned inside).
  func encoded() -> Data
  /// New items on `page`, moved by `offset` (page units), with new identities, on top of the page's own: the command and the new set.
  func pasted(onto page: PageID, offset: Vec2, content: PageContent) -> Relocation?
}

/// One kind's way of finding, reading and writing its items. The lasso asks every registered handler what a loop or a tap picks.
public protocol PageItemHandler {
  var kind: PageItemKind { get }
  /// Where this kind lies in the page (see `ZRank`).
  var zRank: ZRank { get }
  /// What a closed loop (a mask in the page's units) selects on `page`.
  func items(inside mask: LassoMask, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet?
  /// The topmost item whose ink a disc of radius `reach` at `point` touches.
  func item(at point: Vec2, reach: Double, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet?
  func decodeClipItem(_ data: Data) throws -> ClipItem
}

/// The handlers the notebook knows (a registry: the factory of sets, clip items and, with them, tools' view of the page). Kept in z
/// order, lowest rank first, whatever order they were registered in.
public final class PageItemRegistry {
  public private(set) var handlers: [PageItemHandler]

  public init(handlers: [PageItemHandler]) { self.handlers = handlers.enumerated().sorted(by: Self.bottomUp).map { $0.element } }

  /// Today's: the strokes (the images are added by the app, which owns an image store).
  public static func standard() -> PageItemRegistry { PageItemRegistry(handlers: [StrokeItemHandler()]) }

  /// Adds a handler, or replaces the one of its kind; the order follows the ranks, not the call order.
  public func register(_ handler: PageItemHandler) {
    var all = handlers.filter { $0.kind != handler.kind }
    all.append(handler)
    handlers = all.enumerated().sorted(by: Self.bottomUp).map { $0.element }
  }

  /// Ascending rank; two of one rank keep the order they were given in.
  private static func bottomUp(_ a: (offset: Int, element: PageItemHandler), _ b: (offset: Int, element: PageItemHandler)) -> Bool {
    a.element.zRank == b.element.zRank ? a.offset < b.offset : a.element.zRank < b.element.zRank
  }

  public func handler(for kind: PageItemKind) -> PageItemHandler? { handlers.first { $0.kind == kind } }

  /// Everything the loop selects, one set per kind, the lowest kind first (images, then strokes). Empty when nothing.
  public func items(inside mask: LassoMask, on page: PageID, pageSize: Vec2, content: PageContent) -> [PageItemSet] {
    handlers.compactMap { $0.items(inside: mask, on: page, pageSize: pageSize, content: content) }
  }

  /// The one thing a tap picks: of the kinds, the topmost one that has something there (strokes before images).
  public func item(at point: Vec2, reach: Double, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet? {
    for handler in handlers.reversed() {
      if let set = handler.item(at: point, reach: reach, on: page, pageSize: pageSize, content: content) { return set }
    }
    return nil
  }
}
