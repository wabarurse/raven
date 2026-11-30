import Foundation

/// JavaScript regular expressions on NSRegularExpression (ICU), for the
/// ports of the former TypeScript notes engine that must match the TypeScript character for
/// character. The source pattern is written exactly as in the TypeScript and
/// translated where the two engines differ:
///
/// - `\s` / `\S`: JavaScript's white space set (ICU's lacks U+000B and U+FEFF)
/// - `\w` / `\W` / `\d` / `\D`: ASCII only (ICU's are Unicode-aware)
/// - `.`: everything but `\n \r U+2028 U+2029` (ICU also stops at U+0085)
/// - `^` / `$`: start / end of input, or of a line under the `m` flag, with
///   JavaScript's four line terminators (ICU treats `\r\n` as one and stops
///   at more characters; a bare `$` also matches before a final newline)
/// - a literal `[` inside a character class (ICU reads it as a nested set)
///
/// Offsets are UTF-16 code units on both sides (NSString), which is what the
/// TypeScript's string indices are.
enum JSRegex {
  static let whiteSpace = "\\t\\n\\x0B\\f\\r \\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000\\ufeff"
  private static let lineTerminators = "\\n\\r\\u2028\\u2029"

  /// `flags`: any of `i`, `m`, `s` (`g` and `u` are how the caller iterates and are accepted and ignored).
  static func make(_ source: String, _ flags: String = "") -> NSRegularExpression {
    var options: NSRegularExpression.Options = []
    if flags.contains("i") { options.insert(.caseInsensitive) }
    // The pattern is a compile-time constant from the TypeScript source: a
    // failure here is a programming error caught by the first test run.
    // swiftlint:disable:next force_try
    return try! NSRegularExpression(pattern: translate(source, multiline: flags.contains("m"), dotAll: flags.contains("s")), options: options)
  }

  static func translate(_ source: String, multiline: Bool, dotAll: Bool) -> String {
    var out = ""
    var inClass = false
    var index = source.startIndex
    while index < source.endIndex {
      let c = source[index]
      let next = source.index(after: index)
      if c == "\\", next < source.endIndex {
        let escaped = source[next]
        switch escaped {
        case "s": out += inClass ? whiteSpace : "[\(whiteSpace)]"
        case "S": out += "[^\(whiteSpace)]"
        case "w": out += inClass ? "A-Za-z0-9_" : "[A-Za-z0-9_]"
        case "W": out += "[^A-Za-z0-9_]"
        case "d": out += inClass ? "0-9" : "[0-9]"
        case "D": out += "[^0-9]"
        default: out += "\\" + String(escaped)
        }
        index = source.index(after: next)
        continue
      }
      if inClass {
        if c == "]" { inClass = false; out += "]" } else if c == "[" { out += "\\[" } else { out.append(c) }
      } else {
        switch c {
        case "[": inClass = true; out += "["
          // A leading `^` and a `]` right after it belong to the class.
          if next < source.endIndex, source[next] == "^" { out += "^"; index = next }
        case ".": out += dotAll ? "[\\s\\S]" : "[^\(lineTerminators)]"
        case "^": out += multiline ? "(?<![^\(lineTerminators)])" : "\\A"
        case "$": out += multiline ? "(?![^\(lineTerminators)])" : "\\z"
        default: out.append(c)
        }
      }
      index = source.index(after: index)
    }
    return out
  }
}

/// One match: the whole range plus capture groups (nil where a group did not take part).
struct JSMatch {
  let result: NSTextCheckingResult
  let text: NSString

  var range: NSRange { result.range }
  var index: Int { result.range.location }
  var end: Int { NSMaxRange(result.range) }
  var string: String { text.substring(with: result.range) }

  func group(_ n: Int) -> String? {
    guard n < result.numberOfRanges else { return nil }
    let range = result.range(at: n)
    return range.location == NSNotFound ? nil : text.substring(with: range)
  }
}

extension NSRegularExpression {
  /// `text.matchAll(re)`.
  func matches(_ text: NSString) -> [JSMatch] {
    matches(in: text as String, options: [], range: NSRange(location: 0, length: text.length)).map { JSMatch(result: $0, text: text) }
  }

  /// `re.exec(text)` without the `g` flag: the first match.
  func first(_ text: NSString) -> JSMatch? {
    firstMatch(in: text as String, options: [], range: NSRange(location: 0, length: text.length)).map { JSMatch(result: $0, text: text) }
  }

  func test(_ text: NSString) -> Bool { first(text) != nil }

  /// `text.replace(re, fn)` with the `g` flag: every match replaced by `transform`'s result.
  func replaceAll(_ text: NSString, _ transform: (JSMatch) -> String) -> NSString {
    let found = matches(text)
    if found.isEmpty { return text }
    let out = NSMutableString()
    var at = 0
    for match in found {
      out.append(text.substring(with: NSRange(location: at, length: match.index - at)))
      out.append(transform(match))
      at = match.end
    }
    out.append(text.substring(from: at))
    return out
  }

  /// `text.replace(re, fn)` without the `g` flag: the first match only.
  func replaceFirst(_ text: NSString, _ transform: (JSMatch) -> String) -> NSString {
    guard let match = first(text) else { return text }
    return (text.substring(to: match.index) + transform(match) + text.substring(from: match.end)) as NSString
  }
}

/// The JavaScript string functions the ports lean on, on UTF-16 code units.
enum JSString {
  private static let trimRe = JSRegex.make("^\\s+|\\s+$", "g")
  private static let trimEndRe = JSRegex.make("\\s+$")

  /// `text.trim()`.
  static func trim(_ text: NSString) -> NSString { trimRe.replaceAll(text) { _ in "" } }
  static func trim(_ text: String) -> String { trim(text as NSString) as String }
  /// `text.trimEnd()`.
  static func trimEnd(_ text: NSString) -> NSString { trimEndRe.replaceAll(text) { _ in "" } }

  /// `text.slice(from, to)` for indices already inside the string.
  static func slice(_ text: NSString, _ from: Int, _ to: Int? = nil) -> NSString {
    let start = max(0, min(from, text.length))
    let end = max(start, min(to ?? text.length, text.length))
    return text.substring(with: NSRange(location: start, length: end - start)) as NSString
  }

  /// `text.lastIndexOf(needle, from)`: the last occurrence starting at or before `from`, or -1.
  static func lastIndexOf(_ text: NSString, _ needle: String, _ from: Int) -> Int {
    let needle = needle as NSString
    let start = max(0, min(from, text.length - needle.length))
    if text.length < needle.length { return -1 }
    let range = text.range(of: needle as String, options: [.backwards, .literal], range: NSRange(location: 0, length: start + needle.length))
    return range.location == NSNotFound ? -1 : range.location
  }

  /// `text.indexOf(needle)`, or -1.
  static func indexOf(_ text: NSString, _ needle: String, from: Int = 0) -> Int {
    if (needle as NSString).length == 0 { return min(from, text.length) }
    if from >= text.length { return -1 }
    let range = text.range(of: needle, options: [.literal], range: NSRange(location: from, length: text.length - from))
    return range.location == NSNotFound ? -1 : range.location
  }

  /// `text.split(separator)` for a non-empty literal separator.
  static func split(_ text: NSString, _ separator: String) -> [NSString] {
    var parts: [NSString] = []
    var at = 0
    let length = (separator as NSString).length
    while true {
      let found = indexOf(text, separator, from: at)
      if found < 0 || at > text.length { break }
      parts.append(slice(text, at, found))
      at = found + length
    }
    parts.append(slice(text, min(at, text.length)))
    return parts
  }

  /// The replacement patterns `String.prototype.replace` expands in a string
  /// replacement when the search value is a string or a regex without groups:
  /// `$$`, `$&`, `` $` `` and `$'`. Anything else after `$` stays literal.
  static func expandReplacement(_ template: String, matched: String, before: String, after: String) -> String {
    var out = ""
    var chars = Array(template)[...]
    while let c = chars.first {
      chars = chars.dropFirst()
      guard c == "$", let next = chars.first else { out.append(c); continue }
      switch next {
      case "$": out += "$"; chars = chars.dropFirst()
      case "&": out += matched; chars = chars.dropFirst()
      case "`": out += before; chars = chars.dropFirst()
      case "'": out += after; chars = chars.dropFirst()
      default: out += "$"
      }
    }
    return out
  }

  /// `text.replace(search, replacement)` with a string search value: the first
  /// occurrence, with the replacement patterns expanded.
  static func replaceFirst(_ text: NSString, _ search: String, _ replacement: String) -> NSString {
    let at = indexOf(text, search)
    if at < 0 { return text }
    let end = at + (search as NSString).length
    let before = text.substring(to: at), after = text.substring(from: end)
    return (before + expandReplacement(replacement, matched: search, before: before, after: after) + after) as NSString
  }

  /// `encodeURI(text)`.
  static func encodeURI(_ text: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789;,/?:@&=+$-_.!~*'()#")
    return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
  }

  /// `decodeURIComponent(text)`, nil where JavaScript throws (a malformed escape).
  static func decodeURIComponent(_ text: String) -> String? {
    let units = Array(text.utf16)
    var index = 0
    // Every `%` must start a two-digit hex escape; Foundation then checks the bytes are UTF-8.
    while index < units.count {
      if units[index] == 0x25 {
        guard index + 2 < units.count, isHex(units[index + 1]), isHex(units[index + 2]) else { return nil }
        index += 3
      } else {
        index += 1
      }
    }
    return text.removingPercentEncoding
  }

  private static func isHex(_ unit: UInt16) -> Bool {
    (0x30...0x39).contains(unit) || (0x41...0x46).contains(unit) || (0x61...0x66).contains(unit)
  }
}
