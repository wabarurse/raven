import Foundation

/// A rectangle of page units, as the wire spells it.
public struct WireRect: Codable, Equatable {
  public var x: Double
  public var y: Double
  public var w: Double
  public var h: Double

  public init(x: Double, y: Double, w: Double, h: Double) {
    self.x = x
    self.y = y
    self.w = w
    self.h = h
  }
}

/// The body of POST /v1/ask.
public struct AskRequest: Encodable, Equatable {
  public struct Notebook: Encodable, Equatable {
    public var id: String
    public var title: String
    public init(id: String, title: String) {
      self.id = id
      self.title = title
    }
  }

  public struct Page: Encodable, Equatable {
    public var id: String
    public var number: Int
    public var count: Int
    public var width: Double
    public var height: Double
    /// "dark" or "light": the paper the owner sees, so the agent picks colours that can be read on it.
    public var paper: String
    public init(id: String, number: Int, count: Int, width: Double, height: Double, paper: String = "light") {
      self.id = id
      self.number = number
      self.count = count
      self.width = width
      self.height = height
      self.paper = paper
    }
  }

  /// The lassoed part of the page: where it is (page units) and its picture (PNG, opaque paper background, 2000 px at most on the long side).
  public struct Selection: Encodable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var png: Data
    public var pixelsPerUnit: Double
    public init(x: Double, y: Double, w: Double, h: Double, png: Data, pixelsPerUnit: Double) {
      self.x = x
      self.y = y
      self.w = w
      self.h = h
      self.png = png
      self.pixelsPerUnit = pixelsPerUnit
    }
  }

  /// The pen in hand: a size and legibility hint.
  public struct Ink: Encodable, Equatable {
    public var color: String
    public var width: Double
    public init(color: String, width: Double) {
      self.color = color
      self.width = width
    }
  }

  public var v = 1
  public var id: String
  public var question: String
  public var notebook: Notebook
  public var page: Page
  public var selection: Selection
  public var free: [WireRect]
  public var ink: Ink

  public init(id: String = UUID().uuidString.lowercased(), question: String, notebook: Notebook, page: Page, selection: Selection, free: [WireRect], ink: Ink) {
    self.id = id
    self.question = question
    self.notebook = notebook
    self.page = page
    self.selection = selection
    self.free = Array(free.prefix(5))
    self.ink = ink
  }
}
