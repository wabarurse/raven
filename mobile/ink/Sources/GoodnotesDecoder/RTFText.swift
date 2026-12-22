import Foundation

/// The words of an RTF string (a text box's field 6), for the report: control words, groups that are not text (font and colour tables, `\*` destinations) and braces
/// are dropped, `\par` and `\line` become a line break, `\'hh` is the Windows-1252 character, `\uN` the Unicode one. Not a renderer: formatting is ignored.
public enum RTFText {
  public static func plain(_ bytes: [UInt8]) -> String {
    let text = String(decoding: bytes, as: UTF8.self)
    guard text.hasPrefix("{\\rtf") else { return "" }
    let chars = Array(text.unicodeScalars)
    var out = ""
    var i = 0
    var depth = 0
    var skipDepth: Int?
    let hidden: Set<String> = ["fonttbl", "colortbl", "stylesheet", "info", "expandedcolortbl", "listtable", "listoverridetable", "generator"]
    func word(from start: Int) -> (name: String, number: Int?, end: Int) {
      var j = start
      var name = ""
      while j < chars.count, chars[j].properties.isAlphabetic, chars[j].isASCII { name.unicodeScalars.append(chars[j]); j += 1 }
      var digits = ""
      if j < chars.count, chars[j] == "-" { digits.append("-"); j += 1 }
      while j < chars.count, ("0"..."9").contains(chars[j]) { digits.unicodeScalars.append(chars[j]); j += 1 }
      if j < chars.count, chars[j] == " " { j += 1 }
      return (name, Int(digits), j)
    }
    while i < chars.count {
      let c = chars[i]
      switch c {
      case "{":
        depth += 1
        i += 1
        if i < chars.count, chars[i] == "\\" {
          if i + 1 < chars.count, chars[i + 1] == "*" { skipDepth = skipDepth ?? depth } else if skipDepth == nil, hidden.contains(word(from: i + 1).name) { skipDepth = depth }
        }
      case "}":
        if skipDepth == depth { skipDepth = nil }
        depth -= 1
        i += 1
      case "\\":
        guard i + 1 < chars.count else { i += 1; continue }
        let next = chars[i + 1]
        if next == "'" {
          if i + 3 < chars.count, let v = UInt8(String(String.UnicodeScalarView([chars[i + 2], chars[i + 3]])), radix: 16), skipDepth == nil { out.unicodeScalars.append(Self.windows1252(v)) }
          i += 4
        } else if next.properties.isAlphabetic, next.isASCII {
          let w = word(from: i + 1)
          if skipDepth == nil {
            switch w.name {
            case "par", "line": out += "\n"
            case "tab": out += " "
            case "u":
              if let n = w.number, let scalar = Unicode.Scalar(UInt32(n < 0 ? n + 65536 : n)) { out.unicodeScalars.append(scalar) }
            default: break
            }
          }
          i = w.name == "u" && w.end < chars.count && chars[w.end] != "\\" && chars[w.end] != "{" && chars[w.end] != "}" ? w.end + 1 : w.end
        } else {
          if skipDepth == nil, next == "{" || next == "}" || next == "\\" { out.unicodeScalars.append(next) }
          i += 2
        }
      case "\r", "\n":
        i += 1
      default:
        if skipDepth == nil { out.unicodeScalars.append(c) }
        i += 1
      }
    }
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func windows1252(_ byte: UInt8) -> Unicode.Scalar {
    let high: [UInt8: UInt32] = [0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039,
                                 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC, 0x99: 0x2122,
                                 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178]
    return Unicode.Scalar(high[byte] ?? UInt32(byte)) ?? "?"
  }
}
