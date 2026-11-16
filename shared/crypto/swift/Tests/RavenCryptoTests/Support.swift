import Foundation
import XCTest
@testable import RavenCrypto

/// shared/crypto/vectors, found from this file's path.
func vectors(_ name: String) -> JSONValue {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../vectors/\(name)").standardized
    let data = try! Data(contentsOf: url)
    return try! JSONValue.parse(data, code: .malformed)
}

extension JSONValue {
    func s(_ k: String) -> String {
        guard let v = self[k]?.stringValue else { fatalError("\(k) is not a string in \(self)") }
        return v
    }
    func hex(_ k: String) -> [UInt8] { try! Bytes.fromHex(s(k)) }
    func list(_ k: String) -> [JSONValue] { self[k]?.arrayValue ?? [] }
    func int(_ k: String) -> Int { Int(self[k]!.intValue!) }
    func kids(_ k: String) -> [UInt16] { list(k).map { UInt16($0.intValue!) } }
    var bool: Bool? { boolValue }
}

/// The SPEC.md §9 code a throwing body produced, or "no error".
func code(_ body: () throws -> Any?) -> String {
    do {
        _ = try body()
        return "no error"
    } catch let e as CryptoError {
        return e.code.rawValue
    } catch {
        return "unexpected \(error)"
    }
}

func pattern(_ n: Int) -> [UInt8] { (0..<n).map { UInt8($0 % 251) } }

func blobRef(_ v: JSONValue) throws -> BlobRef {
    BlobRef(type: try ItemType.parse(v.s("type")), itemId: v.s("itemId"), blobId: v.s("blobId"), kind: try BlobKind.parse(v.s("kind")))
}

/// Runs every case, collects failures, and fails once at the end with all of them.
final class Cases {
    let name: String
    var run = 0
    var failures = [String]()
    init(_ name: String) { self.name = name }
    func eq<T: Equatable>(_ label: String, _ got: T, _ want: T) {
        run += 1
        if got != want { failures.append("\(label): got \(got), want \(want)") }
    }
    func check(_ label: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        run += 1
        if !ok { failures.append("\(label): \(detail())") }
    }
    func done(file: StaticString = #filePath, line: UInt = #line) {
        print("[vectors] \(name): \(run) cases")
        XCTAssert(failures.isEmpty, "\(failures.count) failures in \(name):\n" + failures.joined(separator: "\n"), file: file, line: line)
    }
}
