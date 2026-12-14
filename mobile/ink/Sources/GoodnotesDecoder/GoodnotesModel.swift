import Foundation

/// What a `.goodnotes` file holds, in the file's own terms (page units of the Goodnotes page, floats as stored). The converter (module GoodnotesImport) maps
/// this to ravenink's notebook; nothing here knows ravenink.

public struct GNColor: Equatable {
  public var r: Float, g: Float, b: Float, a: Float
  public init(_ r: Float, _ g: Float, _ b: Float, _ a: Float = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
}

public struct GNPoint: Equatable {
  public var x: Double, y: Double
  public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// One node of a stroke's centre line: a point and the ink's radius there.
public struct GNNode: Equatable {
  public var x: Float, y: Float, r: Float
  public init(x: Float, y: Float, r: Float) { self.x = x; self.y = y; self.r = r }
}

/// A variable-width stroke (`PVariableWidthStroke`): `start`, then quadratic segments each with a control node and an end node. The fill outline Goodnotes
/// stores beside it is derived data and is not read.
public struct GNStroke: Equatable {
  public var color: GNColor
  public var start: GNNode
  public var segments: [(control: GNNode, end: GNNode)]

  public init(color: GNColor, start: GNNode, segments: [(control: GNNode, end: GNNode)]) {
    self.color = color
    self.start = start
    self.segments = segments
  }

  public static func == (a: GNStroke, b: GNStroke) -> Bool {
    a.color == b.color && a.start == b.start && a.segments.count == b.segments.count
      && zip(a.segments, b.segments).allSatisfy { $0.control == $1.control && $0.end == $1.end }
  }
}

/// A straight line shape: two end points, a colour and the width the pen had.
public struct GNLine: Equatable {
  public var color: GNColor
  public var from: GNPoint
  public var to: GNPoint
  public var width: Double
  public init(color: GNColor, from: GNPoint, to: GNPoint, width: Double) {
    self.color = color
    self.from = from
    self.to = to
    self.width = width
  }
}

/// A picture on a page. `center`, `size` in page units, `angle` in radians (clockwise on the page, y down), `crop` the shown part as fractions of the picture.
/// No file in hand holds one yet, so the decoder does not produce these (it reports such an item as unparsed); the converter takes them from a model built by a test.
public struct GNImage: Equatable {
  public var data: Data
  public var center: GNPoint
  public var size: GNPoint
  public var angle: Double
  public var crop: (x0: Double, y0: Double, x1: Double, y1: Double)

  public init(data: Data, center: GNPoint, size: GNPoint, angle: Double = 0, crop: (x0: Double, y0: Double, x1: Double, y1: Double) = (0, 0, 1, 1)) {
    self.data = data
    self.center = center
    self.size = size
    self.angle = angle
    self.crop = crop
  }

  public static func == (a: GNImage, b: GNImage) -> Bool {
    a.data == b.data && a.center == b.center && a.size == b.size && a.angle == b.angle && a.crop == b.crop
  }
}

public enum GNContent: Equatable {
  case stroke(GNStroke)
  case line(GNLine)
  case image(GNImage)
}

/// One live item of a page. `z` orders the items of a page, lowest at the back.
public struct GNItem: Equatable {
  public var id: UUID
  public var z: Int
  public var content: GNContent
  public init(id: UUID = UUID(), z: Int, content: GNContent) {
    self.id = id
    self.z = z
    self.content = content
  }
}

public enum GNBackground: Equatable {
  /// One page of an imported PDF (or the template PDF of a Goodnotes paper): the attachment's file and the 0-based page in it.
  case pdf(attachment: UUID, pageIndex: Int)
  case plain(GNColor)
}

public struct GNPage: Equatable {
  public var id: UUID
  /// The page's size in Goodnotes page units.
  public var size: GNPoint
  public var background: GNBackground
  /// Live items in z-order (bottom first).
  public var items: [GNItem]
  public init(id: UUID, size: GNPoint, background: GNBackground, items: [GNItem] = []) {
    self.id = id
    self.size = size
    self.background = background
    self.items = items
  }
}

public struct GNAttachment: Equatable {
  public var id: UUID
  public var data: Data
  public init(id: UUID, data: Data) { self.id = id; self.data = data }
}

public struct GNDocument: Equatable {
  public var title: String
  /// The live pages in reading order.
  public var pages: [GNPage]
  public var attachments: [UUID: GNAttachment]
  public init(title: String, pages: [GNPage], attachments: [UUID: GNAttachment] = [:]) {
    self.title = title
    self.pages = pages
    self.attachments = attachments
  }
}
