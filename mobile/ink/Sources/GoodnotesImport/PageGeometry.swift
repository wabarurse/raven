import Foundation
import GoodnotesDecoder
import InkCore

/// One page's mapping from Goodnotes units to ravenink's: a single uniform factor (the ink keeps its shape and its proportion to the page).
public struct PageGeometry: Equatable {
  public let scale: Double
  public let size: Vec2

  public init(scale: Double, size: Vec2) {
    self.scale = scale
    self.size = size
  }

  public func point(_ p: GNPoint) -> Vec2 { Vec2(p.x * scale, p.y * scale) }
  public func length(_ v: Double) -> Double { v * scale }
}
