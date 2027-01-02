import Foundation

/// A function of x, parsed once and evaluated many times. Written for a graph the model asks for, so it is small and cannot do harm:
/// no variables but x, no assignment, a length limit and a nesting limit. Every value is a Double; a result that is not a number
/// (1/0, sqrt(-1)) is NaN or infinite and the plotter breaks the curve there.
///
/// Grammar (highest binding first): numbers, x, pi, e, calls `sin(...)`, parentheses; `^` (right to left: 2^3^2 = 2^9); unary `-` and `+`
/// (so -x^2 = -(x^2) and 2^-x works); `*` and `/`; `+` and `-`. Multiplication may be left out: `2x`, `2(x+1)`, `(x+1)(x-1)`,
/// `x sin(x)`, `2pi`, `xsin(x)`. Functions: sin cos tan asin acos atan sqrt abs ln (natural) log (base 10) exp. Radians.
public struct MathExpression: Equatable {
  public enum ParseError: Error, Equatable {
    case empty
    case tooLong
    case tooDeep
    case unexpected(String)
    case unknownName(String)
  }

  public static let maximumLength = 200
  public static let maximumDepth = 32

  fileprivate indirect enum Node: Equatable {
    case number(Double)
    case x
    case negate(Node)
    case binary(Character, Node, Node)
    case call(Function, Node)
  }

  fileprivate enum Function: String, CaseIterable {
    case sin, cos, tan, asin, acos, atan, sqrt, abs, ln, log, exp

    func apply(_ v: Double) -> Double {
      switch self {
      case .sin: return Foundation.sin(v)
      case .cos: return Foundation.cos(v)
      case .tan: return Foundation.tan(v)
      case .asin: return Foundation.asin(v)
      case .acos: return Foundation.acos(v)
      case .atan: return Foundation.atan(v)
      case .sqrt: return Foundation.sqrt(v)
      case .abs: return Swift.abs(v)
      case .ln: return Foundation.log(v)
      case .log: return Foundation.log10(v)
      case .exp: return Foundation.exp(v)
      }
    }
  }

  private let root: Node

  public init(_ text: String) throws {
    guard text.count <= MathExpression.maximumLength else { throw ParseError.tooLong }
    var parser = Parser(tokens: try Tokenizer.tokens(text))
    root = try parser.parse()
  }

  public func value(at x: Double) -> Double { MathExpression.evaluate(root, x) }

  private static func evaluate(_ node: Node, _ x: Double) -> Double {
    switch node {
    case .number(let v): return v
    case .x: return x
    case .negate(let n): return -evaluate(n, x)
    case .call(let f, let n): return f.apply(evaluate(n, x))
    case .binary(let op, let l, let r):
      let a = evaluate(l, x), b = evaluate(r, x)
      switch op {
      case "+": return a + b
      case "-": return a - b
      case "*": return a * b
      case "/": return a / b
      default: return pow(a, b)
      }
    }
  }
}

private enum Token: Equatable {
  case number(Double)
  case name(String)
  case symbol(Character)
}

private enum Tokenizer {
  static let constants = ["pi", "e", "x"]

  static func tokens(_ text: String) throws -> [Token] {
    var out: [Token] = []
    let chars = Array(text.replacingOccurrences(of: "π", with: "pi").replacingOccurrences(of: "**", with: "^").replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "·", with: "*").replacingOccurrences(of: "−", with: "-"))
    var i = 0
    while i < chars.count {
      let c = chars[i]
      if c.isWhitespace {
        i += 1
      } else if c.isASCII, c.isNumber || c == "." {
        var j = i
        while j < chars.count, chars[j].isASCII, chars[j].isNumber || chars[j] == "." { j += 1 }
        if j < chars.count, chars[j] == "e" || chars[j] == "E", exponentFollows(chars, j + 1) {
          j += 1
          if chars[j] == "+" || chars[j] == "-" { j += 1 }
          while j < chars.count, chars[j].isASCII, chars[j].isNumber { j += 1 }
        }
        guard let v = Double(String(chars[i..<j])), v.isFinite else { throw MathExpression.ParseError.unexpected(String(chars[i..<j])) }
        out.append(.number(v))
        i = j
      } else if c.isASCII, c.isLetter {
        var j = i
        while j < chars.count, chars[j].isASCII, chars[j].isLetter { j += 1 }
        out.append(contentsOf: try split(String(chars[i..<j]).lowercased()))
        i = j
      } else if "+-*/^()".contains(c) {
        out.append(.symbol(c))
        i += 1
      } else {
        throw MathExpression.ParseError.unexpected(String(c))
      }
    }
    return out
  }

  private static func exponentFollows(_ chars: [Character], _ at: Int) -> Bool {
    var k = at
    if k < chars.count, chars[k] == "+" || chars[k] == "-" { k += 1 }
    return k < chars.count && chars[k].isASCII && chars[k].isNumber
  }

  /// A run of letters is one name, or several written together (`xsin`, `pix`): the longest known name at each place.
  private static func split(_ word: String) throws -> [Token] {
    let known = MathExpression.Function.allCases.map(\.rawValue) + constants
    var rest = Substring(word)
    var out: [Token] = []
    while !rest.isEmpty {
      guard let name = known.filter({ rest.hasPrefix($0) }).max(by: { $0.count < $1.count }) else {
        throw MathExpression.ParseError.unknownName(word)
      }
      out.append(.name(name))
      rest = rest.dropFirst(name.count)
    }
    return out
  }
}

private struct Parser {
  let tokens: [Token]
  var position = 0
  var depth = 0

  init(tokens: [Token]) { self.tokens = tokens }

  mutating func parse() throws -> MathExpression.Node {
    guard !tokens.isEmpty else { throw MathExpression.ParseError.empty }
    let node = try sum()
    if position < tokens.count { throw MathExpression.ParseError.unexpected(describe(tokens[position])) }
    return node
  }

  private func describe(_ token: Token) -> String {
    switch token {
    case .number(let v): return String(v)
    case .name(let s): return s
    case .symbol(let c): return String(c)
    }
  }

  private var current: Token? { position < tokens.count ? tokens[position] : nil }

  private mutating func enter() throws {
    depth += 1
    if depth > MathExpression.maximumDepth { throw MathExpression.ParseError.tooDeep }
  }

  private mutating func sum() throws -> MathExpression.Node {
    try enter()
    defer { depth -= 1 }
    var left = try product()
    while case .symbol(let c)? = current, c == "+" || c == "-" {
      position += 1
      left = .binary(c, left, try product())
    }
    return left
  }

  private mutating func product() throws -> MathExpression.Node {
    var left = try unary()
    while true {
      if case .symbol(let c)? = current, c == "*" || c == "/" {
        position += 1
        left = .binary(c, left, try unary())
      } else if startsFactor() {
        left = .binary("*", left, try power())
      } else {
        return left
      }
    }
  }

  private func startsFactor() -> Bool {
    switch current {
    case .number?, .name?: return true
    case .symbol("(")?: return true
    default: return false
    }
  }

  private mutating func unary() throws -> MathExpression.Node {
    if case .symbol(let c)? = current, c == "-" || c == "+" {
      position += 1
      try enter()
      defer { depth -= 1 }
      let inner = try unary()
      return c == "-" ? .negate(inner) : inner
    }
    return try power()
  }

  private mutating func power() throws -> MathExpression.Node {
    let base = try primary()
    if case .symbol("^")? = current {
      position += 1
      try enter()
      defer { depth -= 1 }
      return .binary("^", base, try unary())
    }
    return base
  }

  private mutating func primary() throws -> MathExpression.Node {
    guard let token = current else { throw MathExpression.ParseError.unexpected("end") }
    position += 1
    switch token {
    case .number(let v):
      return .number(v)
    case .symbol("("):
      let inner = try sum()
      guard case .symbol(")")? = current else { throw MathExpression.ParseError.unexpected("missing )") }
      position += 1
      return inner
    case .name(let name):
      switch name {
      case "x": return .x
      case "pi": return .number(Double.pi)
      case "e": return .number(M_E)
      default:
        guard let function = MathExpression.Function(rawValue: name) else { throw MathExpression.ParseError.unknownName(name) }
        guard case .symbol("(")? = current else { throw MathExpression.ParseError.unexpected("\(name) needs (") }
        position += 1
        let argument = try sum()
        guard case .symbol(")")? = current else { throw MathExpression.ParseError.unexpected("missing )") }
        position += 1
        return .call(function, argument)
      }
    case .symbol(let c):
      throw MathExpression.ParseError.unexpected(String(c))
    }
  }
}
