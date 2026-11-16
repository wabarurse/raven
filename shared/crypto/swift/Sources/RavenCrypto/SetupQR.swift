// The setup QR payload (SPEC.md §8, plan D9): server URL + API token + Secret Key, never the
// password or a vault key.  raven-setup:v1?server=<pct>&token=<pct>&sk=<formatted Secret Key>

public let SETUP_PREFIX = "raven-setup:v1?"

public struct SetupPayload: CustomStringConvertible, CustomReflectable {
    public let server: String
    public let token: String
    public let secretKey: SecretKey
    public init(server: String, token: String, secretKey: SecretKey) {
        self.server = server
        self.token = token
        self.secretKey = secretKey
    }
    public var description: String { "SetupPayload(server: \(server), token: [redacted], secretKey: \(secretKey))" }
    public var customMirror: Mirror { Mirror(self, children: ["server": server]) }
}

public enum SetupQR {
    /// Percent-encode every UTF-8 byte outside `A–Z a–z 0–9 - . _ ~`, upper-case hex.
    public static func pctEncode(_ s: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var out = [UInt8]()
        for b in s.utf8 {
            let unreserved = (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39)
                || b == 0x2d || b == 0x2e || b == 0x5f || b == 0x7e
            if unreserved { out.append(b) } else { out += [0x25, hex[Int(b >> 4)], hex[Int(b & 15)]] }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func hexVal(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x41 + 10
        case 0x61...0x66: return c - 0x61 + 10
        default: return nil
        }
    }

    /// `%XX` in either case → byte; `+` stays a literal plus; the bytes must be UTF-8.
    static func pctDecode(_ s: Substring) throws -> String {
        let b = Array(s.utf8)
        var out = [UInt8]()
        var i = 0
        while i < b.count {
            if b[i] == 0x25 {
                guard i + 2 < b.count, let h = hexVal(b[i + 1]), let l = hexVal(b[i + 2]) else {
                    throw fail(.malformed, "bad percent-encoding")
                }
                out.append(h << 4 | l)
                i += 3
            } else {
                out.append(b[i])
                i += 1
            }
        }
        guard let str = Bytes.strictUTF8(out) else { throw fail(.malformed, "percent-encoding is not UTF-8") }
        return str
    }

    static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

    static func isLoopback(_ host: String) -> Bool {
        if host == "localhost" || host == "[::1]" { return true }
        guard host.utf8.starts(with: "127.".utf8) else { return false }
        let parts = host.utf8.dropFirst(4).split(separator: 0x2e, omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { p in
            (1...3).contains(p.count) && p.allSatisfy(isDigit) && Int(String(decoding: p, as: UTF8.self))! <= 255
        }
    }

    /// §8 server rule: `https://` + host, or `http://` only for a loopback host; printable ASCII,
    /// no user info, optional port. `code` is what a syntax problem reports.
    public static func checkServerURL(_ url: String, code: ErrorCode) throws {
        let u = Array(url.utf8)
        guard !u.isEmpty, u.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e }) else {
            throw fail(code, "server must be printable ASCII without spaces")
        }
        let http: Bool
        let rest: ArraySlice<UInt8>
        if u.starts(with: "https://".utf8) {
            http = false
            rest = u[8...]
        } else if u.starts(with: "http://".utf8) {
            http = true
            rest = u[7...]
        } else {
            throw fail(code, "server must start with https:// or http://")
        }
        let end = rest.firstIndex(where: { $0 == 0x2f || $0 == 0x3f || $0 == 0x23 }) ?? rest.endIndex
        let authority = rest[rest.startIndex..<end]
        guard !authority.contains(0x40) else { throw fail(code, "server must not carry user info") }
        let host: ArraySlice<UInt8>
        let port: ArraySlice<UInt8>
        if authority.first == 0x5b {  // "[" (hex | ":" | ".")+ "]"
            guard let close = authority.firstIndex(of: 0x5d) else { throw fail(code, "server host") }
            let inner = authority[(authority.startIndex + 1)..<close]
            guard !inner.isEmpty, inner.allSatisfy({ isDigit($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0) || $0 == 0x3a || $0 == 0x2e })
            else { throw fail(code, "server host") }
            host = authority[authority.startIndex...close]
            port = authority[(close + 1)...]
        } else {
            let e = authority.firstIndex(where: { $0 == 0x3a || $0 == 0x5b || $0 == 0x5d }) ?? authority.endIndex
            guard e > authority.startIndex else { throw fail(code, "server host") }
            host = authority[authority.startIndex..<e]
            port = authority[e...]
        }
        if !port.isEmpty {
            let digits = port.dropFirst()
            guard port.first == 0x3a, (1...5).contains(digits.count), digits.allSatisfy(isDigit) else { throw fail(code, "server host") }
        }
        let lower = String(decoding: host.map { ($0 >= 0x41 && $0 <= 0x5a) ? $0 + 32 : $0 }, as: UTF8.self)
        if http && !isLoopback(lower) { throw fail(.insecureServer, "http:// is only allowed for a loopback server") }
    }

    public static func format(_ p: SetupPayload) throws -> String {
        try checkServerURL(p.server, code: .invalidArgument)
        return "\(SETUP_PREFIX)server=\(pctEncode(p.server))&token=\(pctEncode(p.token))&sk=\(SecretKeys.format(p.secretKey))"
    }

    /// `raven-setup:v<digits>?` with a version other than v1.
    static func otherVersion(_ input: String) -> Bool {
        let u = Array(input.utf8)
        let p = Array("raven-setup:v".utf8)
        guard u.starts(with: p) else { return false }
        let rest = u[p.count...]
        let digits = rest.prefix(while: isDigit).count
        return digits > 0 && rest.dropFirst(digits).first == 0x3f
    }

    /// Parse a scanned setup code (§8). Unknown fields are ignored; duplicates and missing
    /// fields are `malformed`.
    public static func parse(_ input: String) throws -> SetupPayload {
        guard input.utf8.starts(with: SETUP_PREFIX.utf8) else {
            if otherVersion(input) { throw fail(.unsupportedVersion, "setup QR version") }
            throw fail(.malformed, "not a raven setup code")
        }
        let query = String(decoding: Array(input.utf8.dropFirst(SETUP_PREFIX.utf8.count)), as: UTF8.self)
        var fields = [String: String]()
        for part in query.split(separator: "&", omittingEmptySubsequences: false) {
            guard let eq = part.firstIndex(of: "=") else { throw fail(.malformed, "setup QR field without =") }
            let k = String(part[part.startIndex..<eq])
            guard fields[k] == nil else { throw fail(.malformed, "duplicate setup QR field") }
            fields[k] = try pctDecode(part[part.index(after: eq)...])
        }
        guard let server = fields["server"], let token = fields["token"], let sk = fields["sk"] else {
            throw fail(.malformed, "setup QR needs server, token and sk")
        }
        try checkServerURL(server, code: .malformed)
        return SetupPayload(server: server, token: token, secretKey: try SecretKeys.parse(sk))
    }
}
