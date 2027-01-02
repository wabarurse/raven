import Foundation

/// Every name an op is written with on the wire, in ONE place. The ops are written by a model, one JSON object per line, so
/// shorter keys may save time: renaming one is a change to this file and to docs/orca-draw-contract.md, nowhere else.
public struct OpVocabulary: Equatable {
  public var kind = "k"
  public var color = "color"
  public var width = "width"
  public var page = "page"
  public var points = "points"
  public var from = "from"
  public var to = "to"
  public var x = "x"
  public var y = "y"
  public var w = "w"
  public var h = "h"
  public var size = "size"
  public var text = "text"
  public var maxWidth = "maxWidth"
  public var xRange = "xRange"
  public var yRange = "yRange"
  public var functions = "fns"
  public var axes = "axes"
  public var ids = "ids"
  public var align = "align"

  public var stroke = "stroke"
  public var line = "line"
  public var arrow = "arrow"
  public var rect = "rect"
  public var ellipse = "ellipse"
  public var curve = "curve"
  public var textKind = "text"
  public var graph = "graph"
  public var highlight = "highlight"
  public var diamond = "diamond"
  public var undo = "undo"

  /// The value of `align` that centres text on its x.
  public var center = "center"

  public init() {}

  public static let standard = OpVocabulary()
}
