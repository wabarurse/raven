import XCTest
import InkCore
import InkLibrary
@testable import InkImport
#if canImport(PencilKit)
import PencilKit

/// The importer against the REAL Go server (backend/cmd/api on a throwaway Postgres + MinIO): `npm run test:ravenink:sync` starts the stack and sets RAVEN_REAL_API
/// (a loopback URL) and RAVEN_REAL_API_TOKEN. Hnotes are seeded the way ravenh writes them (blobs first with PUT, then ONE manifest push; real PKDrawing bytes), imported
/// through the real `ServerHnoteSource`, compared with what was seeded, then pushed to /api/inknotes and pulled by a second device. Skipped without the env, so `swift test`
/// never needs a server.
final class RealImportTests: XCTestCase {
  var url: String!
  var token: String!
  let session = URLSession(configuration: .ephemeral)

  override func setUpWithError() throws {
    let env = ProcessInfo.processInfo.environment
    guard let url = env["RAVEN_REAL_API"], let token = env["RAVEN_REAL_API_TOKEN"] else { throw XCTSkip("RAVEN_REAL_API is not set") }
    guard let host = URL(string: url)?.host, host == "127.0.0.1" || host == "localhost" else { throw XCTSkip("the real-server run is for a loopback server only") }
    self.url = url
    self.token = token
  }

  // MARK: Seeding, the way ravenh writes (Sync/SyncClient.swift: blobs first, then one manifest)

  func request(_ method: String, _ path: String, body: Data? = nil, type: String = "application/octet-stream") async throws -> (Data, Int) {
    var r = URLRequest(url: URL(string: url + path)!)
    r.httpMethod = method
    r.httpBody = body
    r.setValue(type, forHTTPHeaderField: "Content-Type")
    r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    let (data, response) = try await session.data(for: r)
    return (data, (response as! HTTPURLResponse).statusCode)
  }

  struct SeedPage { var id: String; var template: String; var drawing: Data?; var preview: Data?; var background: Data?; var images: [(id: String, png: Data, x: Double, y: Double, w: Double, h: Double, rotation: Double)] = [] }
  struct SeedNote { var id: String; var title: String; var pinned: Bool; var layout: String; var pages: [SeedPage] }

  func seed(_ notes: [SeedNote]) async throws {
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let stamp = iso.string(from: Date(timeIntervalSince1970: 1_700_000_000))
    var hnotes: [[String: Any]] = [], pages: [[String: Any]] = [], images: [[String: Any]] = []
    for note in notes {
      for (position, page) in note.pages.enumerated() {
        let base = "/api/hnotes/\(note.id)/pages/\(page.id)/blobs"
        if let d = page.drawing { let (_, c) = try await request("PUT", "\(base)/drawing", body: d); XCTAssertEqual(c, 200) }
        if let p = page.preview { let (_, c) = try await request("PUT", "\(base)/preview", body: p, type: "image/png"); XCTAssertEqual(c, 200) }
        if let b = page.background { let (_, c) = try await request("PUT", "\(base)/background", body: b, type: "image/png"); XCTAssertEqual(c, 200) }
        for image in page.images {
          let (_, c) = try await request("PUT", "\(base)/images/\(image.id)", body: image.png, type: "image/png"); XCTAssertEqual(c, 200)
          images.append(["id": image.id, "hnoteId": note.id, "pageId": page.id, "x": image.x, "y": image.y, "width": image.w, "height": image.h, "rotation": image.rotation, "createdAt": stamp, "updatedAt": stamp])
        }
        pages.append(["id": page.id, "hnoteId": note.id, "position": position, "hasDrawing": page.drawing != nil, "hasPreview": page.preview != nil, "hasBackground": page.background != nil, "template": page.template, "createdAt": stamp, "updatedAt": stamp])
      }
      hnotes.append(["id": note.id, "title": note.title, "isPinned": note.pinned, "layout": note.layout, "hasPreview": note.pages.first?.preview != nil, "createdAt": stamp, "updatedAt": stamp])
    }
    let body = try JSONSerialization.data(withJSONObject: ["clientTime": stamp, "hnotes": hnotes, "pages": pages, "images": images, "deletes": ["hnotes": [], "pages": [], "images": []]])
    let (answer, code) = try await request("POST", "/api/hnotes/sync/push", body: body, type: "application/json")
    XCTAssertEqual(code, 200, String(data: answer, encoding: .utf8) ?? "")
  }

  func snapshotJSON() async throws -> NSArray {
    let (data, code) = try await request("GET", "/api/hnotes/sync/snapshot")
    XCTAssertEqual(code, 200)
    let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    return (root["data"] as! [String: Any])["hnotes"] as! NSArray
  }

  // MARK: The test

  func pkBounds(_ data: Data) throws -> CGRect { try PKDrawing(data: data).bounds }

  func testSeededHnotesImportAndRoundTripThroughTheRealServer() async throws {
    let suffix = UUID().uuidString.lowercased().prefix(8)
    func id() -> String { UUID().uuidString.lowercased() }
    let paged = id(), pinned = id(), canvas = id()
    let (p1, p2, p3, c1) = (id(), id(), id(), id())
    let dense = PKFixtures.dense(count: 80)
    let drawing1 = PKFixtures.data(dense)
    let drawing2 = PKFixtures.data([PKFixtures.stroke(PKFixtures.circle(cx: 400, cy: 500, r: 120)), PKFixtures.stroke(PKFixtures.line(from: 50, to: 700, y: 900), type: .marker, color: PlatformColor.yellow)])
    let drawing3 = PKFixtures.data([PKFixtures.stroke(PKFixtures.circle(cx: 200, cy: 300, r: 60)), PKFixtures.stroke(PKFixtures.circle(cx: 500, cy: 700, r: 90))])
    let drawingC = PKFixtures.data([PKFixtures.stroke(PKFixtures.line(from: -1200, to: -900, y: -800)), PKFixtures.stroke(PKFixtures.line(from: 100, to: 400, y: 100)), PKFixtures.stroke(PKFixtures.line(from: 2800, to: 3300, y: 2600))])
    let picture = makePNG(width: 300, height: 150)
    try await seed([
      SeedNote(id: paged, title: "Real paged \(suffix)", pinned: false, layout: "pages", pages: [
        SeedPage(id: p1, template: "grid-dark", drawing: drawing1, preview: makePNG(width: 1640, height: 2122), background: nil, images: [(id: id(), png: picture, x: 0.5, y: 0.1, w: 0.4, h: 0.1, rotation: 0.25)]),
        SeedPage(id: p2, template: "blank", drawing: drawing2, preview: nil, background: makePNG(width: 1275, height: 1650, gray: 0.8)),
      ]),
      SeedNote(id: pinned, title: "Real pinned \(suffix)", pinned: true, layout: "pages", pages: [SeedPage(id: p3, template: "grid", drawing: drawing3, preview: nil, background: nil)]),
      SeedNote(id: canvas, title: "Real canvas \(suffix)", pinned: false, layout: "infinite", pages: [SeedPage(id: c1, template: "grid-dark", drawing: drawingC, preview: nil, background: nil)]),
    ])
    let before = try await snapshotJSON()
    XCTAssertGreaterThanOrEqual(before.count, 3)

    // Import through the real server door.
    let root = tempDirectory("real-import")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try NotebookLibrary(root: root)
    let settings = SyncSettings(defaults: UserDefaults(suiteName: "real-import-\(UUID().uuidString)")!, tokens: MemoryTokenStore(token), isTestRun: true, testURL: url)
    let importer = try HnoteImporter(source: ServerHnoteSource(settings: settings), library: library, decoder: PencilKitDrawingDecoder())
    let summary = await importer.run()
    XCTAssertNil(summary.stopped)
    XCTAssertEqual(summary.failed.count, 0, "\(summary.failed)")
    XCTAssertEqual(summary.imported.count, before.count)

    // Compare with what was seeded: titles, bookmark, page counts, stroke counts, bounds, pictures, backgrounds.
    let a = try XCTUnwrap(library.record(UUID(uuidString: paged)!))
    XCTAssertEqual(a.title, "Real paged \(suffix)")
    XCTAssertEqual(a.pageCount, 2)
    XCTAssertTrue(a.hasPDF, "the background page is a PDF page")
    XCTAssertTrue(try XCTUnwrap(library.record(UUID(uuidString: pinned)!)).bookmarked)
    let pagedBook = try NotebookStorage.readAll(at: library.packageURL(a.id))
    XCTAssertEqual(pagedBook.strokes[pagedBook.pages[0].id]?.count, 80)
    XCTAssertEqual(pagedBook.strokes[pagedBook.pages[1].id]?.count, 2)
    XCTAssertEqual(pagedBook.pages[0].background.template, .gridDark)
    XCTAssertNotNil(pagedBook.pages[1].background.pdfPage)
    XCTAssertEqual(pagedBook.images[pagedBook.pages[0].id]?.count, 1)
    // The preview said 1640 px: natural width 820, so k = 612 / 820; the ink's bounds are the PencilKit drawing's bounds times k (one unit of slack for caps).
    let k = 612.0 / 820.0
    let pk = try pkBounds(drawing1)
    var lo = Vec2(.infinity, .infinity), hi = Vec2(-.infinity, -.infinity)
    for s in pagedBook.strokes[pagedBook.pages[0].id]! { for n in s.nodes { lo = Vec2(min(lo.x, Double(n.x)), min(lo.y, Double(n.y))); hi = Vec2(max(hi.x, Double(n.x)), max(hi.y, Double(n.y))) } }
    XCTAssertEqual(lo.x, Double(pk.minX) * k, accuracy: 8 * k + 1)
    XCTAssertEqual(hi.x, Double(pk.maxX) * k, accuracy: 8 * k + 1)
    XCTAssertEqual(hi.y, Double(pk.maxY) * k, accuracy: 8 * k + 1)
    let ledger = try XCTUnwrap(importer.ledgerEntries.first { $0.hnoteID == paged })
    XCTAssertEqual(ledger.widthSource, .preview)
    XCTAssertEqual(ledger.naturalWidth, 820)

    // The infinite canvas is one page that holds all three strokes, nothing outside it.
    let canvasBook = try NotebookStorage.readAll(at: library.packageURL(UUID(uuidString: canvas)!))
    XCTAssertEqual(canvasBook.pages.count, 1)
    let page = canvasBook.pages[0]
    let canvasStrokes = canvasBook.strokes[page.id] ?? []
    XCTAssertEqual(canvasStrokes.count, 3)
    let rect = Rect(origin: .zero, size: page.size)
    XCTAssertTrue(canvasStrokes.allSatisfy { $0.nodes.allSatisfy { rect.contains($0.point) } })
    XCTAssertGreaterThan(page.size.x, 612)

    // A second run changes nothing, and the hnotes on the server are untouched (the same snapshot, byte for byte after sorting keys).
    let again = await importer.run()
    XCTAssertEqual(again.imported.count, 0)
    let after = try await snapshotJSON()
    let enc = { (a: NSArray) in try JSONSerialization.data(withJSONObject: a, options: [.sortedKeys]) }
    XCTAssertEqual(try enc(before), try enc(after), "importing never writes to the server's hnotes")

    // The whole road: the imported notebooks go up to /api/inknotes and a second device receives them with their strokes.
    let sender = SyncEngine(library: library, api: InkApi(settings: settings))
    let sent = try await sender.sync()
    XCTAssertGreaterThanOrEqual(sent.pushed, 3)
    let root2 = tempDirectory("real-import-2")
    defer { try? FileManager.default.removeItem(at: root2) }
    let library2 = try NotebookLibrary(root: root2)
    let receiver = SyncEngine(library: library2, api: InkApi(settings: settings))
    _ = try await receiver.sync()
    let got = try XCTUnwrap(library2.record(UUID(uuidString: paged)!))
    XCTAssertEqual(got.title, "Real paged \(suffix)")
    let gotBook = try NotebookStorage.readAll(at: library2.packageURL(got.id))
    XCTAssertEqual(gotBook.strokes.values.reduce(0) { $0 + $1.count }, 82)
    XCTAssertEqual(gotBook.pages.count, 2)
    XCTAssertTrue(try XCTUnwrap(library2.record(UUID(uuidString: pinned)!)).bookmarked)

    // A third device runs the import before its first pull: the server's ink notebooks are looked up, nothing is imported twice (no conflict copies).
    let root3 = tempDirectory("real-import-3")
    defer { try? FileManager.default.removeItem(at: root3) }
    let library3 = try NotebookLibrary(root: root3)
    let late = try HnoteImporter(source: ServerHnoteSource(settings: settings), lookup: InkApiNotebookLookup(api: InkApi(settings: settings)), library: library3, decoder: PencilKitDrawingDecoder())
    let lateRun = await late.run()
    XCTAssertNil(lateRun.stopped)
    XCTAssertEqual(lateRun.imported.count, 0)
    XCTAssertEqual(lateRun.items.filter { $0.outcome == .onServer }.count, before.count)
    _ = try await SyncEngine(library: library3, api: InkApi(settings: settings)).sync()
    for case let h as NSDictionary in before { XCTAssertNotNil(library3.record(HnoteImporter.notebookID(for: h["id"] as? String ?? "")), "the sync brings it") }
    XCTAssertFalse(library3.records.contains { $0.title.contains(suffix) && $0.title.contains("conflict copy") }, "no conflict copy of an imported notebook")
  }
}
#endif
