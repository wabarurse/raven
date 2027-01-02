import Foundation

/// The conversation of one card: its id (the same for every follow-up; a new lasso is a new card and another conversation) and what was asked and answered so far. The
/// answer is kept as the text received, which is what the model is shown of its own earlier turns.
public struct AskConversation: Equatable {
  public struct Turn: Equatable {
    public var question: String
    public var answer: String
    public init(question: String, answer: String) {
      self.question = question
      self.answer = answer
    }
  }

  public let id: String
  public private(set) var turns: [Turn]

  public init(id: String = UUID().uuidString.lowercased(), turns: [Turn] = []) {
    self.id = id
    self.turns = turns
  }

  public mutating func record(question: String, answer: String) { turns.append(Turn(question: question, answer: answer)) }
}

/// The body of POST <agent>/v1/chat/completions: the chat as OpenAI spells it (every earlier turn as text, the newest with the picture of the lassoed area), and
/// what only raven knows under `raven`.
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

  /// Where the lassoed part is on the page (page units) and how many picture pixels go to a unit; the picture itself is the newest message's image.
  public struct Selection: Encodable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var pixelsPerUnit: Double
    public init(x: Double, y: Double, w: Double, h: Double, pixelsPerUnit: Double) {
      self.x = x
      self.y = y
      self.w = w
      self.h = h
      self.pixelsPerUnit = pixelsPerUnit
    }
  }

  /// The card the answer is drawn on (card units): the width of its drawing area and how far the answers before this one reach down (0 on a new card).
  public struct Card: Encodable, Equatable {
    public var width: Double
    public var usedHeight: Double
    public init(width: Double, usedHeight: Double) {
      self.width = width
      self.usedHeight = usedHeight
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

  /// What the newest turn is about.
  public struct Raven: Encodable, Equatable {
    public var conversation: String
    public var notebook: Notebook
    public var page: Page
    public var selection: Selection
    public var card: Card
    public var ink: Ink

    public init(conversation: String, notebook: Notebook, page: Page, selection: Selection, card: Card, ink: Ink) {
      self.conversation = conversation
      self.notebook = notebook
      self.page = page
      self.selection = selection
      self.card = card
      self.ink = ink
    }
  }

  public var history: [AskConversation.Turn]
  public var question: String
  /// The picture of the lassoed area: PNG, opaque, within the picture limits.
  public var png: Data
  public var raven: Raven

  public init(history: [AskConversation.Turn] = [], question: String, png: Data, raven: Raven) {
    self.history = history
    self.question = question
    self.png = png
    self.raven = raven
  }

  private enum CodingKeys: String, CodingKey { case model, stream, messages, raven }

  public func encode(to encoder: Encoder) throws {
    var root = encoder.container(keyedBy: CodingKeys.self)
    try root.encode("raven", forKey: .model)
    try root.encode(true, forKey: .stream)
    var messages = root.nestedUnkeyedContainer(forKey: .messages)
    for turn in history {
      try messages.encode(TextMessage(role: "user", content: turn.question))
      try messages.encode(TextMessage(role: "assistant", content: turn.answer))
    }
    try messages.encode(PictureMessage(text: question, url: "data:image/png;base64," + png.base64EncodedString()))
    try root.encode(raven, forKey: .raven)
  }

  private struct TextMessage: Encodable {
    var role: String
    var content: String
  }

  private struct PictureMessage: Encodable {
    var text: String
    var url: String
    private enum Keys: String, CodingKey { case role, content }
    private enum Part: String, CodingKey { case type, text, image_url }
    private enum Image: String, CodingKey { case url }

    func encode(to encoder: Encoder) throws {
      var message = encoder.container(keyedBy: Keys.self)
      try message.encode("user", forKey: .role)
      var parts = message.nestedUnkeyedContainer(forKey: .content)
      var words = parts.nestedContainer(keyedBy: Part.self)
      try words.encode("text", forKey: .type)
      try words.encode(text, forKey: .text)
      var picture = parts.nestedContainer(keyedBy: Part.self)
      try picture.encode("image_url", forKey: .type)
      var image = picture.nestedContainer(keyedBy: Image.self, forKey: .image_url)
      try image.encode(url, forKey: .url)
    }
  }
}
