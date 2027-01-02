import XCTest
import InkCore
import InkRender
@testable import InkLibrary

/// A clock the tests move by hand.
final class TestClock {
  var time = Date(timeIntervalSince1970: 1_800_000_000)
  func tick(_ seconds: TimeInterval = 10) { time = time.addingTimeInterval(seconds) }
  var now: () -> Date { { [self] in time } }
}

func temporaryDirectory(_ name: String = "ink-library") -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
}

/// Writes one stroke into page `index` of a notebook package, through the engine's own storage (so the package is a real one).
func writeStroke(into package: URL, page index: Int = 0, seed: Int = 1) throws {
  let opened = try NotebookStorage.open(at: package, makePages: { [] })
  let page = opened.pages[index]
  let store = StrokeStore()
  let stroke = Stroke(id: store.makeStrokeID(), color: InkColor(hex: UInt32(0x102030 + seed)), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 20 + Double(seed)), radius: 1), to: StrokeNode(Vec2(80, 60), radius: 2)))
  var existing = (try? opened.storage.readStrokes(for: page.id)) ?? []
  existing.append(stroke)
  try opened.storage.write(pages: opened.pages, strokes: [page.id: existing])
}

func strokeCount(in package: URL) throws -> Int {
  try NotebookStorage.readAll(at: package).strokes.values.reduce(0) { $0 + $1.count }
}

/// The ink notebooks server in memory: the same rules as backend/internal/inknotes (last-writer-wins per notebook by base revision and edit clock,
/// tombstones, blobs by name), behind the transport seam. It records every request so a test can see what went up.
final class FakeInkServer: ApiTransport {
  struct Row {
    var notebook: WireNotebook
    var deleted = false
  }
  var rows: [String: Row] = [:]
  /// Folders, as the server keeps them (flat, with tombstones).
  var folders: [String: (folder: WireFolder, deleted: Bool)] = [:]
  var blobs: [String: Data] = [:]
  var revision: Int64 = 0
  var requests: [URLRequest] = []
  var routesExist = true
  /// A server from before folders: it never sends them, ignores the ones pushed and stores no folder on a notebook.
  var legacy = false
  var offline = false
  /// The next pull answers as if nothing had changed (another device pushed between this device's pull and its push).
  var hidePullOnce = false
  /// Called when a blob is downloaded (a test changes the device's notebook in the middle of a download).
  var onBlobGet: ((String) -> Void)?
  /// Page pictures, as backend/internal/inknotes keeps them: notebook id -> "page/hash" -> PNG bytes. `previewRoutes` false = a server from before them.
  var previews: [String: [String: Data]] = [:]
  var previewRoutes = true
  /// The next n picture uploads fail as if the connection dropped.
  var failPictureUploads = 0
  /// Each picture upload takes this long (a slow link).
  var pictureDelay: TimeInterval = 0
  var onPictureUpload: ((String) -> Void)?
  var pictureUploads: [String] { requests.filter { $0.httpMethod == "PUT" && $0.url!.path.contains("/blobs/preview/") }.map { String($0.url!.path.split(separator: "/").suffix(3).joined(separator: "/")) } }
  var puts: [String] { requests.filter { $0.httpMethod == "PUT" }.map { $0.url!.path } }

  private func answer(_ status: Int, _ body: Data = Data(), for request: URLRequest) -> (Data, HTTPURLResponse) {
    (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }

  private struct Envelope<V: Encodable>: Encodable { let data: V }

  private func data<T: Encodable>(_ value: T) -> Data { try! WireDates.encoder().encode(Envelope(data: value)) }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    if offline { throw URLError(.notConnectedToInternet) }
    guard routesExist else { return answer(404, Data("404 page not found".utf8), for: request) }
    let path = request.url!.path.replacingOccurrences(of: "/api/inknotes/", with: "")
    switch (request.httpMethod ?? "GET", path) {
    case ("GET", "sync/pull"):
      if hidePullOnce {
        hidePullOnce = false
        return answer(200, data(WirePullResponse(revision: 0)), for: request)
      }
      let since = Int64(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "since" }!.value!)!
      let live = rows.values.filter { !$0.deleted && $0.notebook.revision > since }.map { $0.notebook }.sorted { $0.revision < $1.revision }
      let dead = rows.values.filter { $0.deleted && $0.notebook.revision > since }.map { WireTombstone(id: $0.notebook.id, revision: $0.notebook.revision, editedAt: $0.notebook.editedAt) }
      let liveFolders = folders.values.filter { !$0.deleted && $0.folder.revision > since }.map { $0.folder }.sorted { $0.revision < $1.revision }
      let deadFolders = folders.values.filter { $0.deleted && $0.folder.revision > since }.map { WireTombstone(id: $0.folder.id, revision: $0.folder.revision, editedAt: $0.folder.editedAt) }
      return answer(200, data(WirePullResponse(notebooks: live, deleted: dead, folders: liveFolders, deletedFolders: deadFolders, revision: max(revision, since))), for: request)
    case ("POST", "sync/push"):
      let body = try WireDates.decoder().decode(WirePushRequest.self, from: request.httpBody!)
      var results: [WirePushResult] = []
      let folderResults = legacy ? [] : body.folders.map { apply(folder: $0) }
      for var incoming in body.notebooks {
        if legacy { incoming.folderId = nil }
        results.append(apply(incoming))
      }
      return answer(200, data(WirePushResponse(results: results, folderResults: folderResults)), for: request)
    default:
      let parts = path.split(separator: "/").map(String.init)
      if parts.count == 2, parts[1] == "previews", request.httpMethod == "GET" {
        guard previewRoutes else { return answer(404, Data("404 page not found".utf8), for: request) }
        let list = (previews[parts[0]] ?? [:]).map { key, png -> WirePreview in
          let bits = key.split(separator: "/").map(String.init)
          return WirePreview(pageId: bits[0], hash: bits[1], size: png.count)
        }.sorted { $0.pageId + $0.hash < $1.pageId + $1.hash }
        return answer(200, data(list), for: request)
      }
      if parts.count == 5, parts[1] == "blobs", parts[2] == "preview" {
        guard previewRoutes else { return answer(400, Data(#"{"code":"VALIDATION","message":"kind must be manifest, page, asset or cover"}"#.utf8), for: request) }
        if request.httpMethod == "PUT" {
          if pictureDelay > 0 { try await Task.sleep(nanoseconds: UInt64(pictureDelay * 1_000_000_000)) }
          if failPictureUploads > 0 { failPictureUploads -= 1; throw URLError(.networkConnectionLost) }
          guard let row = rows[parts[0]], !row.deleted else { return answer(404, Data(#"{"code":"NOT_FOUND","message":"notebook not found"}"#.utf8), for: request) }
          let body = request.httpBody ?? Data()
          guard !body.isEmpty, body.count <= 3 << 20 else { return answer(400, Data(#"{"code":"VALIDATION","message":"a page picture is 3 MB at most"}"#.utf8), for: request) }
          previews[parts[0], default: [:]][parts[3] + "/" + parts[4]] = body
          onPictureUpload?(parts[3] + "/" + parts[4])
          return answer(200, data(["key": path]), for: request)
        }
        if let png = previews[parts[0]]?[parts[3] + "/" + parts[4]] { return answer(200, png, for: request) }
        return answer(404, Data(#"{"code":"NOT_FOUND","message":"picture not found"}"#.utf8), for: request)
      }
      guard parts.count >= 3, parts[1] == "blobs" else { return answer(404, Data(), for: request) }
      let key = path
      if request.httpMethod == "PUT" {
        // As the Go server: a blob named by a hash must have those bytes.
        if parts[2] != "cover", parts.last != Digest.hex(request.httpBody ?? Data()) { return answer(400, Data(#"{"code":"VALIDATION","message":"hash"}"#.utf8), for: request) }
        blobs[key] = request.httpBody
        return answer(200, data(["key": key]), for: request)
      }
      if let blob = blobs[key] { onBlobGet?(key); return answer(200, blob, for: request) }
      return answer(404, Data(#"{"code":"NOT_FOUND","message":"blob not found"}"#.utf8), for: request)
    }
  }

  private func apply(_ incoming: WireNotebook) -> WirePushResult {
    let existing = rows[incoming.id]
    var write = false, conflict = false, reject = false
    switch existing {
    case nil: write = !incoming.deleted
    case let e?:
      if e.deleted && incoming.deleted { break }
      if incoming.baseRevision == e.notebook.revision { write = true }
      else if incoming.editedAt > e.notebook.editedAt { write = true; conflict = true }
      else { reject = true; conflict = true }
    }
    if reject {
      var server = existing!.notebook
      server.deleted = existing!.deleted
      return WirePushResult(id: incoming.id, status: "rejected", revision: server.revision, conflict: true, server: server)
    }
    var replaced: WireNotebook?
    if write, conflict, let e = existing, !e.deleted { replaced = e.notebook }
    if write {
      revision += 1
      var row = Row(notebook: incoming, deleted: incoming.deleted)
      row.notebook.revision = revision
      row.notebook.baseRevision = 0
      if incoming.deleted, var e = existing { e.notebook.revision = revision; e.notebook.editedAt = incoming.editedAt; e.deleted = true; row = e }
      rows[incoming.id] = row
      prunePictures(of: row)
    }
    return WirePushResult(id: incoming.id, status: "applied", revision: rows[incoming.id]?.notebook.revision ?? 0, conflict: conflict, server: replaced, folderId: rows[incoming.id]?.notebook.folderId)
  }

  /// After an applied push: a page keeps the picture of its current hash once that one is there (until then the older one stays); a page that is gone loses its pictures; a deleted notebook all.
  private func prunePictures(of row: Row) {
    let id = row.notebook.id
    guard var held = previews[id] else { return }
    if row.deleted { previews[id] = nil; return }
    let current = Dictionary(uniqueKeysWithValues: row.notebook.pages.map { ($0.id.lowercased(), $0.hash.lowercased()) })
    for key in held.keys {
      let bits = key.split(separator: "/").map(String.init)
      guard let hash = current[bits[0]] else { held[key] = nil; continue }
      if bits[1] != hash, held[bits[0] + "/" + hash] != nil { held[key] = nil }
    }
    previews[id] = held
  }

  private func nameTaken(_ name: String, under parent: String?, except: String) -> Bool {
    folders.values.contains { !$0.deleted && $0.folder.id != except && $0.folder.parentId == parent && $0.folder.name.lowercased() == name.lowercased() }
  }

  private func freeName(_ name: String, under parent: String?, except: String) -> String {
    var candidate = name, n = 2
    while nameTaken(candidate, under: parent, except: except) { candidate = "\(name) \(n)"; n += 1 }
    return candidate
  }

  private func liveParent(_ id: String?) -> String? {
    var at = id
    while let current = at, let row = folders[current], row.deleted { at = row.folder.parentId }
    return at
  }

  /// The folder rules of backend/internal/inknotes (last-writer-wins, the very same folder again is nothing, a taken name gets a suffix, a delete moves its contents up
  /// or deletes them too), without the tree checks the Go tests cover.
  private func apply(folder incoming: WireFolder) -> WireFolderResult {
    let existing = folders[incoming.id]
    if let e = existing, !e.deleted, !incoming.deleted, e.folder.name == incoming.name, e.folder.parentId == incoming.parentId {
      return WireFolderResult(id: incoming.id, status: "applied", revision: e.folder.revision)
    }
    var write = false, conflict = false
    switch existing {
    case nil: write = !incoming.deleted
    case let e?:
      if e.deleted && incoming.deleted { break }
      if incoming.baseRevision == e.folder.revision { write = true }
      else if incoming.editedAt > e.folder.editedAt { write = true; conflict = true }
      else {
        var server = e.folder
        server.deleted = e.deleted
        return WireFolderResult(id: incoming.id, status: "rejected", revision: e.folder.revision, conflict: true, server: server)
      }
    }
    guard write else { return WireFolderResult(id: incoming.id, status: "applied", revision: existing?.folder.revision ?? 0) }
    if incoming.deleted, let e = existing {
      let parent = liveParent(e.folder.parentId)
      if incoming.deleteContents {
        var ids: Set<String> = [incoming.id]
        var grew = true
        while grew { grew = false; for f in folders.values where !f.deleted && f.folder.parentId.map({ ids.contains($0) }) == true && ids.insert(f.folder.id).inserted { grew = true } }
        for id in ids where id != incoming.id { revision += 1; folders[id]?.deleted = true; folders[id]?.folder.revision = revision; folders[id]?.folder.editedAt = incoming.editedAt }
        for (id, row) in rows where !row.deleted && row.notebook.folderId.map({ ids.contains($0) }) == true {
          revision += 1; rows[id]?.deleted = true; rows[id]?.notebook.revision = revision; rows[id]?.notebook.editedAt = incoming.editedAt
        }
      } else {
        folders[incoming.id]?.deleted = true
        for f in folders.values.filter({ !$0.deleted && $0.folder.parentId == incoming.id }).sorted(by: { $0.folder.name < $1.folder.name }) {
          revision += 1
          folders[f.folder.id]?.folder.name = freeName(f.folder.name, under: parent, except: f.folder.id)
          folders[f.folder.id]?.folder.parentId = parent
          folders[f.folder.id]?.folder.revision = revision
        }
        for (id, row) in rows where !row.deleted && row.notebook.folderId == incoming.id {
          revision += 1; rows[id]?.notebook.folderId = parent; rows[id]?.notebook.revision = revision
        }
      }
      revision += 1
      folders[incoming.id]?.deleted = true
      folders[incoming.id]?.folder.revision = revision
      folders[incoming.id]?.folder.editedAt = incoming.editedAt
      return WireFolderResult(id: incoming.id, status: "applied", revision: revision, conflict: conflict)
    }
    let parent = liveParent(incoming.parentId)
    var stored = incoming
    stored.parentId = parent
    stored.name = freeName(incoming.name, under: parent, except: incoming.id)
    stored.baseRevision = 0
    stored.deleted = false
    revision += 1
    stored.revision = revision
    if let e = existing { stored.createdAt = e.folder.createdAt }
    folders[incoming.id] = (stored, false)
    let adjusted = stored.name != incoming.name || stored.parentId != incoming.parentId
    return WireFolderResult(id: incoming.id, status: "applied", revision: revision, conflict: conflict, server: adjusted ? stored : nil)
  }
}

/// One device: a library in its own directory, a sync engine against the shared fake server.
final class Device {
  let clock: TestClock
  let library: NotebookLibrary
  let settings: SyncSettings
  var busy: Set<UUID> = []
  /// The cover this device has drawn (nil: none yet).
  var coverPNG: Data?
  var engine: SyncEngine!

  init(server: ApiTransport, address: String = "http://127.0.0.1:1", clock: TestClock = TestClock()) throws {
    self.clock = clock
    library = try NotebookLibrary(root: temporaryDirectory("device"), now: clock.now)
    settings = SyncSettings(defaults: UserDefaults(suiteName: "ink-test-\(UUID().uuidString)")!)
    settings.serverURL = address
    engine = SyncEngine(library: library, api: InkApi(settings: settings, transport: server), isBusy: { [unowned self] in self.busy.contains($0) }, cover: { [unowned self] _ in self.coverPNG }, now: clock.now)
  }

  deinit { try? FileManager.default.removeItem(at: library.root) }

  @discardableResult
  func sync() async throws -> SyncReport { try await engine.sync() }
}

/// A notebook on `device` with a scanned page in it the way the app makes one: the PDF of the scan kept in the assets by its hash, page 2 a PDF page that
/// refers to it. Returns the record, the asset's name and the PDF's bytes.
func makeScanNotebook(on device: Device) throws -> (record: NotebookRecord, asset: AssetID, pdf: Data) {
  let record = try device.library.create(title: "Scans", template: .gridDark)
  let c = try XCTUnwrap(CGContext(data: nil, width: 850, height: 1100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  c.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 850, height: 1100))
  let scan = try ScanImageEncoder.encode(try XCTUnwrap(c.makeImage()))
  let prepared = try PDFImporter.prepare(try ScanPDFBuilder.makePDF([scan]))
  let package = device.library.packageURL(record.id)
  let opened = try NotebookStorage.open(at: package, makePages: { [] })
  try FileManager.default.createDirectory(at: package.appendingPathComponent("assets"), withIntermediateDirectories: true)
  let asset = try DirectoryAssetStore(notebook: package).put(prepared.data)
  var pages = opened.pages
  pages.insert(Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: asset, index: 0))), at: 1)
  try opened.storage.write(pages: pages, strokes: [:])
  device.clock.tick()
  device.library.noteSaved(record.id, summary: NotebookSummary(pages: pages))
  return (record, asset, prepared.data)
}
