import Foundation

/// The notebook on disk, generation 2: a directory, one file per page, so a page can be loaded when it
/// is needed and saved when it changes (generation 1, `NotebookArchive`, is one file and is read and
/// written whole: about a second each way for 200 pages of 3 000 strokes, three on an A12X, on the main thread).
///
///     name.inkbook/
///       manifest.rinkm      "RINM"  u16 version(3)  u16 flags(0)  u32 pageCount  u64 nextStrokeID
///                           v3 only: string newPageTemplate (varint byte count, utf8: the template pages added next get)
///                           pageCount x ( u32 strokeCount  u32 length  page header[length] )
///                           u32 CRC-32 of every byte before it
///       pages/<uuid>.rinkp  "RINP"  u16 version(3)  u16 flags(0)  u32 length  payload[length]  u32 CRC-32 of every byte before it
///
/// The page header is the page payload (`NotebookArchive.encodePage`) with no strokes: id, size,
/// paper, and (payload version 2) the page's template string. A page file's payload is the same payload with the page's strokes, so both generations share
/// the stroke columns and their exact (bit for bit) round trip. The manifest orders the pages and tells
/// each page's stroke count, so a page without strokes has no file and a reader knows which pages to load.
///
/// Rules: every file is written atomically (a temporary file renamed over the old one), page files
/// before the manifest, and a page file is trusted by its own checksum alone (a crash between the two
/// leaves a manifest one save behind and a page file one save ahead, which is the newer, valid one).
/// A newer version than `currentVersion` is refused (`unsupportedVersion`), never half read; a lower
/// one is read by the code for its version. Version 1 (the single file) is still read by
/// `NotebookFile.load`, and still written by the debug save.
///
/// Version 3 (the page templates of step 1's owner feedback) writes page payload version 2 (template strings,
/// the lined ruling) and the new-page template in the manifest. A version 2 package (written before)
/// has payload version 1: its pages whose paper is a template's come back as that template, any other as a
/// custom paper as saved (`PageTemplate.matching`), and it has no new-page template (nil: the app's default).
/// The page template is authoritative in the MANIFEST: a page file keeps the header it was written with.
public enum NotebookPackage {
  public static let currentVersion = 3
  /// The page payload version a package of `version` holds.
  static func pagePayloadVersion(ofPackage version: Int) -> Int { version >= 3 ? 2 : 1 }
  static let manifestMagic = Data("RINM".utf8)
  static let pageMagic = Data("RINP".utf8)
  public static let manifestName = "manifest.rinkm"
  public static let pagesDirectory = "pages"

  /// A page as the manifest lists it.
  public struct Entry: Equatable {
    public var page: Page
    public var strokeCount: Int

    public init(page: Page, strokeCount: Int) {
      self.page = page
      self.strokeCount = strokeCount
    }
  }

  public static func fileName(for id: PageID) -> String { id.raw.uuidString + ".rinkp" }

  // MARK: Manifest

  public static func encodeManifest(_ entries: [Entry], nextStrokeID: UInt64 = 1, newPageTemplate: PageTemplate = .gridDark) -> Data {
    var w = ByteWriter()
    w.bytes(manifestMagic)
    w.u16(UInt16(currentVersion))
    w.u16(0)
    w.u32(UInt32(entries.count))
    w.u64(nextStrokeID)
    NotebookArchive.writeString(newPageTemplate.string, to: &w)
    for entry in entries {
      let header = NotebookArchive.encodePage(entry.page, strokes: [])
      w.u32(UInt32(entry.strokeCount))
      w.u32(UInt32(header.count))
      w.bytes(header)
    }
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  public static func decodeManifest(_ data: Data) throws -> [Entry] { try decodeManifestWithIDs(data).entries }

  /// The entries, the next free stroke id and the new-page template (nil for a version 2 manifest).
  public static func decodeManifestWithIDs(_ data: Data) throws -> (entries: [Entry], nextStrokeID: UInt64, newPageTemplate: PageTemplate?) {
    var r = ByteReader(data)
    guard data.count >= 4, try r.bytes(4) == manifestMagic else { throw NotebookArchive.Failure.badMagic }
    let version = Int(try r.u16())
    guard version >= 2 else { throw NotebookArchive.Failure.corrupt("manifest version \(version)") }
    guard version <= currentVersion else { throw NotebookArchive.Failure.unsupportedVersion(version) }
    _ = try r.u16()
    guard data.count >= 16 else { throw NotebookArchive.Failure.truncated }
    var trailer = ByteReader(data, offset: data.count - 4)
    guard CRC32.checksum(data.prefix(data.count - 4)) == (try trailer.u32()) else { throw NotebookArchive.Failure.checksumMismatch }
    let count = Int(try r.u32())
    let nextStrokeID = try r.u64()
    let newPageTemplate = version >= 3 ? PageTemplate(string: try NotebookArchive.readString(&r)) : nil
    guard count <= r.remaining / 8 else { throw NotebookArchive.Failure.corrupt("page count \(count) is larger than the file") }
    var entries: [Entry] = []
    for _ in 0..<count {
      let strokeCount = Int(try r.u32())
      let length = Int(try r.u32())
      guard length <= r.remaining - 4 else { throw NotebookArchive.Failure.truncated }
      var header = ByteReader(try r.bytes(length))
      let (page, _) = try NotebookArchive.decodePage(&header, version: pagePayloadVersion(ofPackage: version))
      entries.append(Entry(page: page, strokeCount: strokeCount))
    }
    guard r.remaining == 4 else { throw NotebookArchive.Failure.corrupt("stray bytes after the last page") }
    return (entries, nextStrokeID, newPageTemplate)
  }

  // MARK: Page files

  public static func encodePageFile(_ page: Page, strokes: [Stroke]) -> Data {
    let payload = NotebookArchive.encodePage(page, strokes: strokes)
    var w = ByteWriter()
    w.bytes(pageMagic)
    w.u16(UInt16(currentVersion))
    w.u16(0)
    w.u32(UInt32(payload.count))
    w.bytes(payload)
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  public static func decodePageFile(_ data: Data) throws -> (page: Page, strokes: [Stroke]) {
    var r = ByteReader(data)
    guard data.count >= 4, try r.bytes(4) == pageMagic else { throw NotebookArchive.Failure.badMagic }
    let version = Int(try r.u16())
    guard version >= 2 else { throw NotebookArchive.Failure.corrupt("page version \(version)") }
    guard version <= currentVersion else { throw NotebookArchive.Failure.unsupportedVersion(version) }
    _ = try r.u16()
    guard data.count >= 16 else { throw NotebookArchive.Failure.truncated }
    var trailer = ByteReader(data, offset: data.count - 4)
    guard CRC32.checksum(data.prefix(data.count - 4)) == (try trailer.u32()) else { throw NotebookArchive.Failure.checksumMismatch }
    let length = Int(try r.u32())
    guard length == r.remaining - 4 else { throw NotebookArchive.Failure.corrupt("page length") }
    var payload = ByteReader(try r.bytes(length))
    return try NotebookArchive.decodePage(&payload, version: pagePayloadVersion(ofPackage: version))
  }
}

/// An open notebook directory: the pages from its manifest, the strokes of a page on request, and
/// the writes of what changed. Safe to use from two threads: reads (any thread) and `write` (the
/// autosave queue) meet only at a lock around the stroke counts, and page files are replaced atomically.
public final class NotebookStorage: PageStrokeSource {
  public let url: URL
  private let lock = NSLock()
  private var counts: [PageID: Int] = [:]
  /// Pages that have a file in `pages/`, found when the notebook was opened and kept up to date by `write`. The
  /// manifest's stroke count can be one save behind a page file (a crash between the two writes, a page going from
  /// no strokes to some), and the file is the truth then: a page is read if either says it has strokes.
  private var onDisk: Set<PageID> = []

  public enum Failure: Error, Equatable, CustomStringConvertible {
    case notADirectory
    case missing
    public var description: String {
      switch self {
      case .notADirectory: return "the notebook path is not a notebook directory"
      case .missing: return "there is no notebook there"
      }
    }
  }

  /// Opens the notebook at `url`, or creates it (with `makePages()`) if there is none. A damaged manifest is an error
  /// (the app must not silently replace a notebook it cannot read); a missing one in an empty directory is a new notebook.
  /// `newPageTemplate` is what a notebook it creates keeps as the template of pages added next.
  public static func open(at url: URL, makePages: () -> [Page], newPageTemplate: PageTemplate = .gridDark) throws -> (storage: NotebookStorage, pages: [Page]) {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    if exists && !isDirectory.boolValue { throw Failure.notADirectory }
    let manifest = url.appendingPathComponent(NotebookPackage.manifestName)
    if exists, FileManager.default.fileExists(atPath: manifest.path) {
      let (entries, nextStrokeID, stored) = try NotebookPackage.decodeManifestWithIDs(try Data(contentsOf: manifest))
      let storage = NotebookStorage(url: url, entries: entries, nextStrokeID: nextStrokeID, newPageTemplate: stored)
      return (storage, entries.map { $0.page })
    }
    let pages = makePages()
    let storage = NotebookStorage(url: url, entries: pages.map { NotebookPackage.Entry(page: $0, strokeCount: 0) }, newPageTemplate: newPageTemplate)
    storage.wasCreated = true
    try storage.write(pages: pages, strokes: [:], newPageTemplate: newPageTemplate)
    return (storage, pages)
  }

  /// Reads a whole package (every page's strokes), for tools and tests that want the notebook at once.
  public static func readAll(at url: URL) throws -> NotebookArchive.Contents {
    guard FileManager.default.fileExists(atPath: url.appendingPathComponent(NotebookPackage.manifestName).path) else { throw Failure.missing }
    let (storage, pages) = try open(at: url, makePages: { [] })
    var strokes: [PageID: [Stroke]] = [:]
    for page in pages {
      let list = try storage.readStrokes(for: page.id)
      if !list.isEmpty { strokes[page.id] = list }
    }
    return NotebookArchive.Contents(pages: pages, strokes: strokes, newPageTemplate: storage.newPageTemplate)
  }

  init(url: URL, entries: [NotebookPackage.Entry], nextStrokeID: UInt64 = 1, newPageTemplate: PageTemplate? = nil) {
    self.url = url
    storedNextID = max(nextStrokeID, 1)
    storedNewPageTemplate = newPageTemplate
    for entry in entries { counts[entry.page.id] = entry.strokeCount }
    let directory = url.appendingPathComponent(NotebookPackage.pagesDirectory)
    for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".rinkp") {
      if let id = UUID(uuidString: String(name.dropLast(".rinkp".count))) { onDisk.insert(PageID(id)) }
    }
  }

  private var storedNextID: UInt64
  /// True when this open created the notebook (there was none): launch flags that fill or decorate a notebook apply
  /// to a new one only, never to one the owner has been writing in.
  public private(set) var wasCreated = false

  private var storedNewPageTemplate: PageTemplate?

  /// The template of pages added next, as the manifest has it; nil if the notebook was written before
  /// the manifest kept one (the app then uses its default).
  public var newPageTemplate: PageTemplate? {
    lock.lock(); defer { lock.unlock() }
    return storedNewPageTemplate
  }

  public var nextStrokeID: UInt64 {
    lock.lock(); defer { lock.unlock() }
    return storedNextID
  }

  // MARK: PageStrokeSource

  public func hasStrokes(on page: PageID) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return (counts[page] ?? 0) > 0 || onDisk.contains(page)
  }

  /// A page whose manifest count is above zero but whose file is gone (a crash between removing the file of a page
  /// that was erased empty and writing the manifest) reads as empty: removing the file was the intent.
  public func readStrokes(for page: PageID) throws -> [Stroke] {
    guard hasStrokes(on: page) else { return [] }
    let file = url.appendingPathComponent(NotebookPackage.pagesDirectory).appendingPathComponent(NotebookPackage.fileName(for: page))
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    return try NotebookPackage.decodePageFile(try Data(contentsOf: file)).strokes
  }

  // MARK: Writing

  /// Writes the page files of `strokes` (a page's whole stroke list, replacing its file) and then the manifest for
  /// `pages`. Pages not in `strokes` keep their files. Called on the autosave queue, never on the main thread.
  /// `newPageTemplate` (nil: keep the one the notebook has, the default if none) goes into the manifest.
  public func write(pages: [Page], strokes: [PageID: [Stroke]], newPageTemplate: PageTemplate? = nil) throws {
    let fm = FileManager.default
    let directory = url.appendingPathComponent(NotebookPackage.pagesDirectory)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    var newCounts: [PageID: Int] = [:]
    var highest: UInt64 = 0
    for (id, list) in strokes {
      for stroke in list { highest = max(highest, stroke.id.raw) }
      guard let page = pages.first(where: { $0.id == id }) else { continue }
      let file = directory.appendingPathComponent(NotebookPackage.fileName(for: id))
      if list.isEmpty {
        try? fm.removeItem(at: file)
      } else {
        try NotebookPackage.encodePageFile(page, strokes: list).write(to: file, options: .atomic)
      }
      newCounts[id] = list.count
      lock.lock()
      if list.isEmpty { onDisk.remove(id) } else { onDisk.insert(id) }
      lock.unlock()
    }
    lock.lock()
    for (id, count) in newCounts { counts[id] = count }
    storedNextID = max(storedNextID, highest + 1)
    if let newPageTemplate { storedNewPageTemplate = newPageTemplate }
    let template = storedNewPageTemplate ?? .gridDark
    let entries = pages.map { NotebookPackage.Entry(page: $0, strokeCount: counts[$0.id] ?? 0) }
    let nextID = storedNextID
    lock.unlock()
    try NotebookPackage.encodeManifest(entries, nextStrokeID: nextID, newPageTemplate: template).write(to: url.appendingPathComponent(NotebookPackage.manifestName), options: .atomic)
  }
}
