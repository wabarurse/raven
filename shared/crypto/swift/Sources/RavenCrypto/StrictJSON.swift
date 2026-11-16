// A strict RFC 8259 parser for the JSON this library reads (keysets, file meta, ledgers). Not a
// cryptographic primitive. Foundation's parsers don't fit: JSONSerialization drops a leading
// U+FEFF inside strings (SPEC.md §1), and JSONDecoder silently keeps the FIRST of two members
// with the same name where JavaScript and serde_json keep the LAST, so one keyset could read
// differently per port. This parser refuses duplicate member names outright, keeps every code
// point, keeps member order, and tells integers from fractions (`650000.0` is not an integer).

struct StrictJSON {
    private let b: [UInt8]
    private var i = 0
    private var depth = 0
    private static let maxDepth = 256

    struct Failure: Error {
        let message: String
    }

    static func parse(_ bytes: [UInt8]) throws -> JSONValue {
        var p = StrictJSON(b: bytes)
        p.skipWhitespace()
        let v = try p.value()
        p.skipWhitespace()
        guard p.i == p.b.count else { throw Failure(message: "trailing characters") }
        return v
    }

    private init(b: [UInt8]) { self.b = b }

    private mutating func skipWhitespace() {
        while i < b.count, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0a || b[i] == 0x0d { i += 1 }
    }

    private func peek() -> UInt8? { i < b.count ? b[i] : nil }

    private mutating func expect(_ word: String) throws {
        let w = Array(word.utf8)
        guard i + w.count <= b.count, Array(b[i..<i + w.count]) == w else { throw Failure(message: "invalid literal") }
        i += w.count
    }

    private mutating func value() throws -> JSONValue {
        guard let c = peek() else { throw Failure(message: "unexpected end") }
        switch c {
        case 0x7b: return try object()
        case 0x5b: return try array()
        case 0x22: return .string(try string())
        case 0x74: try expect("true"); return .bool(true)
        case 0x66: try expect("false"); return .bool(false)
        case 0x6e: try expect("null"); return .null
        case 0x2d, 0x30...0x39: return try number()
        default: throw Failure(message: "unexpected character")
        }
    }

    private mutating func object() throws -> JSONValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= StrictJSON.maxDepth else { throw Failure(message: "nested too deeply") }
        i += 1
        var members = [(String, JSONValue)]()
        var seen = Set<[UInt8]>()  // exact code points, not Swift's canonical-equivalence String ==
        skipWhitespace()
        if peek() == 0x7d { i += 1; return .object(members) }
        while true {
            skipWhitespace()
            guard peek() == 0x22 else { throw Failure(message: "expected a member name") }
            let name = try string()
            guard seen.insert(Array(name.utf8)).inserted else { throw Failure(message: "duplicate member \"\(name)\"") }
            skipWhitespace()
            guard peek() == 0x3a else { throw Failure(message: "expected ':'") }
            i += 1
            skipWhitespace()
            members.append((name, try value()))
            skipWhitespace()
            switch peek() {
            case 0x2c: i += 1
            case 0x7d: i += 1; return .object(members)
            default: throw Failure(message: "expected ',' or '}'")
            }
        }
    }

    private mutating func array() throws -> JSONValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= StrictJSON.maxDepth else { throw Failure(message: "nested too deeply") }
        i += 1
        var items = [JSONValue]()
        skipWhitespace()
        if peek() == 0x5d { i += 1; return .array(items) }
        while true {
            skipWhitespace()
            items.append(try value())
            skipWhitespace()
            switch peek() {
            case 0x2c: i += 1
            case 0x5d: i += 1; return .array(items)
            default: throw Failure(message: "expected ',' or ']'")
            }
        }
    }

    private mutating func hex4() throws -> UInt32 {
        guard i + 4 <= b.count else { throw Failure(message: "short \\u escape") }
        var v: UInt32 = 0
        for _ in 0..<4 {
            let c = b[i]
            let d: UInt32
            switch c {
            case 0x30...0x39: d = UInt32(c - 0x30)
            case 0x41...0x46: d = UInt32(c - 0x41 + 10)
            case 0x61...0x66: d = UInt32(c - 0x61 + 10)
            default: throw Failure(message: "bad \\u escape")
            }
            v = v << 4 | d
            i += 1
        }
        return v
    }

    private mutating func string() throws -> String {
        i += 1  // opening quote
        var out = [UInt8]()
        while true {
            guard let c = peek() else { throw Failure(message: "unterminated string") }
            if c == 0x22 { i += 1; break }
            if c < 0x20 { throw Failure(message: "control character in a string") }
            if c != 0x5c {
                out.append(c)
                i += 1
                continue
            }
            i += 1
            guard let e = peek() else { throw Failure(message: "unterminated escape") }
            i += 1
            switch e {
            case 0x22: out.append(0x22)
            case 0x5c: out.append(0x5c)
            case 0x2f: out.append(0x2f)
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0c)
            case 0x6e: out.append(0x0a)
            case 0x72: out.append(0x0d)
            case 0x74: out.append(0x09)
            case 0x75:
                var cp = try hex4()
                if (0xd800...0xdbff).contains(cp) {
                    guard i + 2 <= b.count, b[i] == 0x5c, b[i + 1] == 0x75 else { throw Failure(message: "lone surrogate") }
                    i += 2
                    let lo = try hex4()
                    guard (0xdc00...0xdfff).contains(lo) else { throw Failure(message: "lone surrogate") }
                    cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00)
                } else if (0xdc00...0xdfff).contains(cp) {
                    throw Failure(message: "lone surrogate")
                }
                out.append(contentsOf: Array(String(Character(Unicode.Scalar(cp)!)).utf8))
            default: throw Failure(message: "bad escape")
            }
        }
        // the raw bytes between escapes must be UTF-8 too
        guard let s = Bytes.strictUTF8(out) else { throw Failure(message: "string is not UTF-8") }
        return s
    }

    private mutating func number() throws -> JSONValue {
        let start = i
        if peek() == 0x2d { i += 1 }
        guard let first = peek(), (0x30...0x39).contains(first) else { throw Failure(message: "bad number") }
        if first == 0x30 {
            i += 1
        } else {
            while let c = peek(), (0x30...0x39).contains(c) { i += 1 }
        }
        var integral = true
        if peek() == 0x2e {
            integral = false
            i += 1
            guard let c = peek(), (0x30...0x39).contains(c) else { throw Failure(message: "bad fraction") }
            while let c = peek(), (0x30...0x39).contains(c) { i += 1 }
        }
        if peek() == 0x65 || peek() == 0x45 {
            integral = false
            i += 1
            if peek() == 0x2b || peek() == 0x2d { i += 1 }
            guard let c = peek(), (0x30...0x39).contains(c) else { throw Failure(message: "bad exponent") }
            while let c = peek(), (0x30...0x39).contains(c) { i += 1 }
        }
        let text = String(decoding: b[start..<i], as: UTF8.self)
        if integral, let v = Int64(text) { return .int(v) }
        guard let d = Double(text), d.isFinite else { throw Failure(message: "number out of range") }
        return .double(d)
    }
}
