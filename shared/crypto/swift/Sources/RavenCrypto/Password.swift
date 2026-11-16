// Password preparation (SPEC.md §2.1): trim White_Space (§1), then NFKD, then UTF-8.
import Foundation

public enum Password {
    /// Unicode White_Space (UCD PropList.txt), exactly the SPEC.md §1 set. Not U+FEFF.
    public static let whiteSpace: Set<UInt32> = [
        0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0x85, 0xa0, 0x1680,
        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200a,
        0x2028, 0x2029, 0x202f, 0x205f, 0x3000,
    ]

    public static func isWhiteSpace(_ c: Unicode.Scalar) -> Bool { whiteSpace.contains(c.value) }

    public static func trimWhiteSpace(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        var a = 0
        var b = u.count
        while a < b && isWhiteSpace(u[a]) { a += 1 }
        while b > a && isWhiteSpace(u[b - 1]) { b -= 1 }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: u[a..<b])
        return String(out)
    }

    /// Trim, NFKD, UTF-8. Empty → `bad_password`.
    public static func prepare(_ password: String) throws -> [UInt8] {
        let p = (trimWhiteSpace(password) as NSString).decomposedStringWithCompatibilityMapping
        let bytes = Array(p.utf8)
        guard !bytes.isEmpty else { throw fail(.badPassword, "empty password") }
        return bytes
    }
}
