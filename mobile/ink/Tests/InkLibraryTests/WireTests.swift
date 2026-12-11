import XCTest
@testable import InkLibrary

/// The JSON as the Go server writes it (backend/internal/inknotes: Go's time.Time is RFC 3339 with up to nanoseconds, lists may be empty).
final class WireTests: XCTestCase {
  let pullJSON = """
  {"data":{"notebooks":[{"id":"11111111-1111-4111-8111-111111111111","title":"Maths","bookmarked":true,"pageCount":3,"coverTone":"light","hasCover":false,
  "manifestHash":"\(String(repeating: "a", count: 64))","pages":[{"id":"22222222-2222-4222-8222-222222222222","hash":"\(String(repeating: "b", count: 64))"}],"assets":[],
  "createdAt":"2026-12-01T10:00:00.123456Z","editedAt":"2026-12-01T10:05:00Z","revision":42,"deleted":false}],
  "deleted":[{"id":"33333333-3333-4333-8333-333333333333","revision":43,"editedAt":"2026-12-01T10:06:00.5Z"}],"revision":43,"serverTime":"2026-12-01T10:07:00.000000001Z"}}
  """

  func testAPullResponseDecodes() throws {
    let envelope = try WireDates.decoder().decode(WireEnvelope<WirePullResponse>.self, from: Data(pullJSON.utf8))
    let pull = envelope.data
    XCTAssertEqual(pull.revision, 43)
    let n = try XCTUnwrap(pull.notebooks.first)
    XCTAssertEqual(n.title, "Maths")
    XCTAssertTrue(n.bookmarked)
    XCTAssertEqual(n.pageCount, 3)
    XCTAssertEqual(n.revision, 42)
    XCTAssertEqual(n.pages.count, 1)
    XCTAssertEqual(n.createdAt.timeIntervalSince1970, 1_796_119_200.123, accuracy: 0.001 /* the formatter keeps milliseconds */)
    XCTAssertEqual(n.editedAt.timeIntervalSince1970, 1_796_119_500, accuracy: 0.0001)
    XCTAssertEqual(pull.deleted.first?.revision, 43)
    XCTAssertEqual(pull.deleted.first?.editedAt?.timeIntervalSince1970 ?? 0, 1_796_119_560.5, accuracy: 0.0001)
  }

  func testNullListsAndMissingFieldsAreTolerated() throws {
    let json = #"{"data":{"notebooks":null,"deleted":null,"revision":0}}"#
    XCTAssertEqual(try WireDates.decoder().decode(WireEnvelope<WirePullResponse>.self, from: Data(json.utf8)).data, WirePullResponse())
    let sparse = #"{"id":"x","createdAt":"2026-12-01T10:00:00Z","editedAt":"2026-12-01T10:00:00Z","pages":null}"#
    let n = try WireDates.decoder().decode(WireNotebook.self, from: Data(sparse.utf8))
    XCTAssertEqual(n.pages, [])
    XCTAssertEqual(n.coverTone, "dark")
  }

  func testAPushRequestEncodesWhatTheServerReads() throws {
    let note = WireNotebook(id: "11111111-1111-4111-8111-111111111111", title: "T", createdAt: Date(timeIntervalSince1970: 1_800_000_000.25), editedAt: Date(timeIntervalSince1970: 1_800_000_001), baseRevision: 5, deleted: false)
    let data = try WireDates.encoder().encode(WirePushRequest(clientTime: Date(timeIntervalSince1970: 1_800_000_002), notebooks: [note]))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let first = try XCTUnwrap((json["notebooks"] as? [[String: Any]])?.first)
    for key in ["id", "title", "bookmarked", "pageCount", "coverTone", "hasCover", "manifestHash", "pages", "assets", "createdAt", "editedAt", "revision", "baseRevision", "deleted"] {
      XCTAssertNotNil(first[key], key)
    }
    XCTAssertEqual(first["createdAt"] as? String, "2027-01-15T08:00:00.250Z")
    XCTAssertEqual(first["baseRevision"] as? Int, 5)
  }
}
