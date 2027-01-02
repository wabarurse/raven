import Foundation
import InkCore

/// The numbers of an ask card, in card units (one unit is one page unit at scale 1).
public enum AskCardMetrics {
  /// The width of the drawing area: what the agent is told (`raven.card.width`) and what every op's x is measured in.
  public static let width = 360.0
  /// A card is never shorter than this (the "thinking" state) or taller than this (the client's limit for an answer).
  public static let minimumHeight = 96.0
  public static let maximumHeight = 6000.0
  /// Space kept under the lowest ink.
  public static let bottomMargin = 16.0
  /// How big a new card is shown: a multiple of its 360 units on the page (the ops and `raven.card.width` stay in 360 units; only the drawing is shown smaller, its pen
  /// width and its text with it). The one number to tune.
  public static let defaultScale = 0.75
  /// The corner resize changes the same scale, between these.
  public static let scales = 0.5...2.4
  /// The space between the lassoed area and a card beside it, page units.
  public static let gap = 24.0

  /// The height of a card whose lowest ink is at `inkBottom`.
  public static func height(inkBottom: Double) -> Double { min(max(inkBottom + bottomMargin, minimumHeight), maximumHeight) }

  /// The size of the drawing area on the page.
  public static func size(height: Double, scale: Double) -> Vec2 { Vec2(width * scale, height * scale) }
}

/// One card as plain values: what is needed to draw it again and nothing that lives only while it is on screen. The next change saves these with the notebook
/// (a file of its own, see the PR's notes); nothing here knows the screen, a session or the network.
///
/// `questions[i]` was answered by `answers[i]`, the text exactly as received (op lines). Every position is in the units of the notebook page the card sits on,
/// measured from that page's top left.
public struct AskCardRecord: Equatable {
  public var id: UUID
  public var page: PageID
  /// Where the lassoed area is on the page: what the card's line starts from.
  public var anchor: Rect
  /// The top left of the card's drawing area on the page.
  public var origin: Vec2
  /// 1 is 360 units wide on the page (`AskCardMetrics.defaultScale` at first); the corner resize changes it.
  public var scale: Double
  public var collapsed: Bool
  public var questions: [String]
  public var answers: [String]

  public init(id: UUID = UUID(), page: PageID, anchor: Rect, origin: Vec2, scale: Double = AskCardMetrics.defaultScale, collapsed: Bool = false, questions: [String] = [], answers: [String] = []) {
    self.id = id
    self.page = page
    self.anchor = anchor
    self.origin = origin
    self.scale = min(max(scale, AskCardMetrics.scales.lowerBound), AskCardMetrics.scales.upperBound)
    self.collapsed = collapsed
    self.questions = questions
    self.answers = answers
  }

  /// The card's own page in its one-page notebook (its drawing is kept under this id).
  public var cardPage: PageID { PageID(id) }

  /// The drawing area on the page when the card is `height` units tall (card units).
  public func frame(height: Double) -> Rect { Rect(origin: origin, size: AskCardMetrics.size(height: height, scale: scale)) }

  public var turns: [AskConversation.Turn] { zip(questions, answers).map { AskConversation.Turn(question: $0, answer: $1) } }
}

/// Where a new card goes, on the page of the lassoed area: to the right of it, else to the left, else below, and not over a card that is there already.
public enum AskCardPlacer {
  public enum Side: Equatable { case right, left, below }

  /// `size` is the card as it will look at first (it grows with the answer); `others` are the cards on that page. A side that does not fit the page's width,
  /// or would cover another card, is passed over; below always works (moved down past what is in the way, and it may run past the page's end: the card floats).
  public static func place(anchor: Rect, page: Vec2, size: Vec2, others: [Rect]) -> (origin: Vec2, side: Side) {
    let edge = 8.0, gap = AskCardMetrics.gap
    let top = min(max(anchor.minY, edge), max(page.y - size.y, edge))
    let beside: [(Side, Vec2)] = [(.right, Vec2(anchor.maxX + gap, top)), (.left, Vec2(anchor.minX - gap - size.x, top))]
    for (side, origin) in beside where origin.x >= edge && origin.x + size.x <= page.x - edge {
      if !collides(Rect(origin: origin, size: size), others) { return (origin, side) }
    }
    let x = min(max(anchor.mid.x - size.x / 2, edge), max(page.x - size.x - edge, edge))
    var y = anchor.maxY + gap
    for _ in 0..<others.count + 1 {
      guard let hit = others.first(where: { $0.intersects(Rect(origin: Vec2(x, y), size: size)) }) else { break }
      y = hit.maxY + gap
    }
    return (Vec2(x, y), .below)
  }

  private static func collides(_ rect: Rect, _ others: [Rect]) -> Bool { others.contains { $0.intersects(rect) } }
}

/// The line from the lassoed area to its card: a dot on the area's edge and the point where the line meets the card.
public enum AskCardConnector {
  public static func endpoints(anchor: Rect, card: Rect) -> (dot: Vec2, end: Vec2) {
    let a = anchor.mid, c = card.mid
    let horizontal = abs(c.x - a.x) * anchor.height >= abs(c.y - a.y) * anchor.width
    if horizontal {
      let right = c.x >= a.x
      let dot = Vec2(right ? anchor.maxX : anchor.minX, a.y)
      let end = Vec2(right ? card.minX : card.maxX, min(max(a.y, card.minY), card.maxY))
      return (dot, end)
    }
    let below = c.y >= a.y
    let dot = Vec2(a.x, below ? anchor.maxY : anchor.minY)
    let end = Vec2(min(max(a.x, card.minX), card.maxX), below ? card.minY : card.maxY)
    return (dot, end)
  }
}
