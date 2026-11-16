// Strict encodings (SPEC.md §1). base64 (keyset JSON) is RFC 4648 §4 with `=` padding;
// base64url (envelopes) is §5 without padding. Decoders reject characters outside the alphabet,
// wrong lengths and non-canonical encodings: Foundation decodes, then the result must re-encode
// to exactly the input.
import Foundation

public enum Bytes {
    public static func toBase64(_ b: [UInt8]) -> String { Data(b).base64EncodedString() }

    /// Strict RFC 4648 §4; a failure reports `code` (`bad_keyset` for keysets).
    public static func fromBase64(_ s: String, code: ErrorCode) throws -> [UInt8] {
        guard s.utf8.count % 4 == 0, s.utf8.allSatisfy({ $0 < 0x80 }), let d = Data(base64Encoded: s),
              d.base64EncodedString() == s
        else { throw fail(code, "base64") }
        return [UInt8](d)
    }

    public static func toBase64URL(_ b: [UInt8]) -> String {
        var s = toBase64(b).replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        while s.hasSuffix("=") { s.removeLast() }
        return s
    }

    /// Strict RFC 4648 §5 without padding; a failure reports `code` (`malformed` for envelopes).
    public static func fromBase64URL(_ s: String, code: ErrorCode) throws -> [UInt8] {
        let u = Array(s.utf8)
        let alphabet: (UInt8) -> Bool = { c in
            (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39) || c == 0x2d || c == 0x5f
        }
        guard u.count % 4 != 1, u.allSatisfy(alphabet) else { throw fail(code, "base64url") }
        var std = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        std += String(repeating: "=", count: (4 - u.count % 4) % 4)
        guard let d = Data(base64Encoded: std), toBase64URL([UInt8](d)) == s else { throw fail(code, "base64url") }
        return [UInt8](d)
    }

    /// Strict UTF-8 (Swift's decoder rejects overlongs, surrogates and out-of-range scalars).
    public static func strictUTF8(_ b: [UInt8]) -> String? {
        var scalars = String.UnicodeScalarView()
        let failed = transcode(b.makeIterator(), from: UTF8.self, to: UTF32.self, stoppingOnError: true) {
            scalars.append(Unicode.Scalar($0)!)
        }
        return failed ? nil : String(scalars)
    }

    /// UTF-8 decode; invalid UTF-8 is `malformed`.
    static func fromUTF8(_ b: [UInt8]) throws -> String {
        guard let s = strictUTF8(b) else { throw fail(.malformed, "plaintext is not valid UTF-8") }
        return s
    }

    public static func toHex(_ b: [UInt8]) -> String {
        let h = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(b.count * 2)
        for x in b {
            out.append(h[Int(x >> 4)])
            out.append(h[Int(x & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func fromHex(_ s: String) throws -> [UInt8] {
        func nib(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x61...0x66: return c - 0x61 + 10
            default: return nil
            }
        }
        let u = Array(s.utf8)
        guard u.count % 2 == 0 else { throw fail(.malformed, "bad hex") }
        var out = [UInt8]()
        out.reserveCapacity(u.count / 2)
        var i = 0
        while i < u.count {
            guard let a = nib(u[i]), let b = nib(u[i + 1]) else { throw fail(.malformed, "bad hex") }
            out.append(a << 4 | b)
            i += 2
        }
        return out
    }

    /// JSON string escaping exactly as JavaScript's `JSON.stringify`: `"`, `\` and C0 controls
    /// escaped (`\b \f \n \r \t`, others `\u00xx`), everything else left as UTF-8.
    public static func jsonQuote(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0c}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if c.value < 0x20 {
                    out += String(format: "\\u%04x", c.value)
                } else {
                    out.unicodeScalars.append(c)
                }
            }
        }
        return out + "\""
    }

    static func utf8(_ s: String) -> [UInt8] { Array(s.utf8) }
}
