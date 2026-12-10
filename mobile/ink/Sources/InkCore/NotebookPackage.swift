import Foundation

/// The notebook on disk, generation 2: a directory, one file per page, so a page can be loaded when it
/// is needed and saved when it changes (generation 1, `NotebookArchive`, is one file and is read and
/// written whole: about a second each way for 200 pages of 3 000 strokes, three on an A12X, on the main thread).
///
///     name.inkbook/
///       manifest.rinkm      "RINM"  u16 version(3)  u16 flags(0)  u32 pageCount  u64 nextStrokeID
///                           pageCount x ( u32 strokeCount  [version 3: u32 imageCount]  u32 length  page header[length] )
///                           u32 CRC-32 of every byte before it
///       pages/<uuid>.rinkp  "RINP"  u16 version(3)  u16 flags(0)  u32 length  payload[length]  u32 CRC-32 of every byte before it
///       assets/<sha-256>.img  the bytes of one image exactly as imported (JPEG, PNG or HEIC), named by their SHA-256, written once
///
/// The page header is the version 1 page payload (`NotebookArchive.encodePage`) with no strokes: id, size,
/// paper. A page file's payload is the same payload with the page's strokes, so both generations share
/// the stroke columns and their exact (bit for bit) round trip. The manifest orders the pages and tells
/// each page's stroke count, so a page without strokes has no file and a reader knows which pages to load.
///
/// Rules: every file is written atomically (a temporary file renamed over the old one), page files
/// before the manifest, and a page file is trusted by its own checksum alone (a crash between the two
/// leaves a manifest one save behind and a page file one save ahead, which is the newer, valid one).
/// A newer version than `currentVersion` is refused (`unsupportedVersion`), never half read; a lower
/// one is read by the code for its version. Version 3 (ink step 6, images) adds the images to a page file (the payload's tag 2, see
/// `NotebookArchive`) and the count of a page's images to its manifest entry; version 2 files (PR 3-5 builds) read unchanged: their
/// pages have no images. Version 1 (the single file) is still read by
/// `NotebookFile.load`, and still written by the debug save.
public enum NotebookPackage {
  public static let currentVersion = 3
  static let manifestMagic = Data("RINM".utf8)
  static let pageMagic = Data("RINP".utf8)
  public static let manifestName = "manifest.rinkm"
  public static let pagesDirectory = "pages"

  /// A page as the manifest lists it.
  public struct Entry: Equatable {
    public var page: Page
    public var strokeCount: Int
    public var imageCount: Int

    public init(page: Page, strokeCount: Int, imageCount: Int = 0) {
      self.page = page
      self.strokeCount = strokeCount
      self.imageCount = imageCount
    }
  }

  public static func fileName(for id: PageID) -> String { id.raw.uuidString + ".rinkp" }

  // MARK: Manifest

  public static func encodeManifest(_ entries: [Entry], nextStrokeID: UInt64 = 1) -> Data {
    var w = ByteWriter()
    w.bytes(manifestMagic)
    w.u16(UInt16(currentVersion))
    w.u16(0)
    w.u32(UInt32(entries.count))
    w.u64(nextStrokeID)
    for entry in entries {
      let header = NotebookArchive.encodePage(entry.page, strokes: [])
      w.u32(UInt32(entry.strokeCount))
      w.u32(UInt32(entry.imageCount))
      w.u32(UInt32(header.count))
      w.bytes(header)
    }
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  public static func decodeManifest(_ data: Data) throws -> [Entry] { try decodeManifestWithIDs(data).entries }

  /// The entries and the next free stroke id.
  public static func decodeManifestWithIDs(_ data: Data) throws -> (entries: [Entry], nextStrokeID: UInt64) {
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
    guard count <= r.remaining / 8 else { throw NotebookArchive.Failure.corrupt("page count \(count) is larger than the file") }
    var entries: [Entry] = []
    for _ in 0..<count {
      let strokeCount = Int(try r.u32())
      let imageCount = version >= 3 ? Int(try r.u32()) : 0
      let length = Int(try r.u32())
      guard length <= r.remaining - 4 else { throw NotebookArchive.Failure.truncated }
      var header = ByteReader(try r.bytes(length))
      let (page, _) = try NotebookArchive.decodePage(&header)
      entries.append(Entry(page: page, strokeCount: strokeCount, imageCount: imageCount))
    }
    guard r.remaining == 4 else { throw NotebookArchive.Failure.corrupt("stray bytes after the last page") }
    return (entries, nextStrokeID)
  }

  // MARK: Page files

  public static func encodePageFile(_ page: Page, strokes: [Stroke], images: [ImageItem] = []) -> Data {
    let payload = NotebookArchive.encodePage(page, strokes: strokes, images: images)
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
    let d = try decodePageFileContent(data, strokes: true, images: false)
    return (d.page, d.strokes)
  }

  /// A page file read for what is wanted of it (a stroke source skips the images, an image source skips the strokes' columns).
  static func decodePageFileContent(_ data: Data, strokes: Bool, images: Bool) throws -> NotebookArchive.DecodedPage {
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
    return try NotebookArchive.decodePageContent(&payload, strokes: strokes, images: images)
  }
}

/// An open notebook directory: the pages from its manifest, the strokes of a page on request, and
/// the writes of what changed. Safe to use from two threads: reads (any thread) and `write` (the
/// autosave queue) meet only at a lock around the stroke counts, and page files are replaced atomically.
public final class NotebookStorage: PageStrokeSource, PageImageSource {
  public let url: URL
  private let lock = NSLock()
  private var counts: [PageID: Int] = [:]
  private var imageCounts: [PageID: Int] = [:]
  /// Pages that have a file in `pages/`, found when the notebook was opened and kept up to date by `write`. The
  /// manifest's stroke count can be one save behind a page file (a crash between the two writes, a page going from
  /// no strokes to some), and the file is the truth then: a page is read if either says it has strokes.
  private var onDisk: Set<PageID> = []
  /// Page files written after the manifest (a crash between the two writes): their image count is not in the manifest yet, so their
  /// images are read whatever it says (else the page shows none and its next save drops them).
  private var aheadOfManifest: Set<PageID> = []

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
  public static func open(at url: URL, makePages: () -> [Page]) throws -> (storage: NotebookStorage, pages: [Page]) {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    if exists && !isDirectory.boolValue { throw Failure.notADirectory }
    let manifest = url.appendingPathComponent(NotebookPackage.manifestName)
    if exists, FileManager.default.fileExists(atPath: manifest.path) {
      let (entries, nextStrokeID) = try NotebookPackage.decodeManifestWithIDs(try Data(contentsOf: manifest))
      let storage = NotebookStorage(url: url, entries: entries, nextStrokeID: nextStrokeID)
      return (storage, entries.map { $0.page })
    }
    let pages = makePages()
    let storage = NotebookStorage(url: url, entries: pages.map { NotebookPackage.Entry(page: $0, strokeCount: 0) })
    storage.wasCreated = true
    try storage.write(pages: pages, strokes: [:])
    return (storage, pages)
  }

  /// Reads a whole package (every page's strokes), for tools and tests that want the notebook at once.
  public static func readAll(at url: URL) throws -> NotebookArchive.Contents {
    guard FileManager.default.fileExists(atPath: url.appendingPathComponent(NotebookPackage.manifestName).path) else { throw Failure.missing }
    let (storage, pages) = try open(at: url, makePages: { [] })
    var strokes: [PageID: [Stroke]] = [:]
    var images: [PageID: [ImageItem]] = [:]
    for page in pages {
      let list = try storage.readStrokes(for: page.id)
      if !list.isEmpty { strokes[page.id] = list }
      let pictures = try storage.readImages(for: page.id)
      if !pictures.isEmpty { images[page.id] = pictures }
    }
    return NotebookArchive.Contents(pages: pages, strokes: strokes, images: images)
  }

  init(url: URL, entries: [NotebookPackage.Entry], nextStrokeID: UInt64 = 1) {
    self.url = url
    storedNextID = max(nextStrokeID, 1)
    for entry in entries {
      counts[entry.page.id] = entry.strokeCount
      imageCounts[entry.page.id] = entry.imageCount
    }
    let fm = FileManager.default
    let directory = url.appendingPathComponent(NotebookPackage.pagesDirectory)
    let manifestDate = (try? fm.attributesOfItem(atPath: url.appendingPathComponent(NotebookPackage.manifestName).path))?[.modificationDate] as? Date
    let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for file in files where file.pathExtension == "rinkp" {
      guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
      onDisk.insert(PageID(id))
      // A save writes the page files, then the manifest: a page file at least as new as the manifest is one it does not count.
      if let manifestDate, let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, date >= manifestDate {
        aheadOfManifest.insert(PageID(id))
      }
    }
  }

  private var storedNextID: UInt64
  /// True when this open created the notebook (there was none): launch flags that fill or decorate a notebook apply
  /// to a new one only, never to one the owner has been writing in.
  public private(set) var wasCreated = false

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

  // MARK: PageImageSource

  /// A page has images when the manifest says so, or when its file is ahead of the manifest (a page file that no manifest counts yet:
  /// a crash between the two writes) and may hold some.
  public func hasImages(on page: PageID) -> Bool {
    lock.lock(); defer { lock.unlock() }
    if (imageCounts[page] ?? 0) > 0 { return true }
    return onDisk.contains(page) && ((counts[page] ?? 0) == 0 || aheadOfManifest.contains(page))
  }

  public func readImages(for page: PageID) throws -> [ImageItem] {
    guard hasImages(on: page) else { return [] }
    let file = url.appendingPathComponent(NotebookPackage.pagesDirectory).appendingPathComponent(NotebookPackage.fileName(for: page))
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    return try NotebookPackage.decodePageFileContent(try Data(contentsOf: file), strokes: false, images: true).images
  }

  // MARK: Writing

  /// What the autosave hands the storage for a page: its whole content (a page file replaces the page's file).
  public struct PageSnapshot {
    public var strokes: [Stroke]
    public var images: [ImageItem]

    public init(strokes: [Stroke], images: [ImageItem] = []) {
      self.strokes = strokes
      self.images = images
    }
  }

  /// Writes the page files of `strokes` (a page's whole stroke list, replacing its file) and then the manifest for
  /// `pages`. Pages not in `strokes` keep their files. Called on the autosave queue, never on the main thread.
  public func write(pages: [Page], strokes: [PageID: [Stroke]]) throws {
    try write(pages: pages, content: strokes.mapValues { PageSnapshot(strokes: $0) })
  }

  /// The same with each page's images too: a page with neither strokes nor images has no file.
  public func write(pages: [Page], content: [PageID: PageSnapshot]) throws {
    let fm = FileManager.default
    let directory = url.appendingPathComponent(NotebookPackage.pagesDirectory)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    var newCounts: [PageID: (strokes: Int, images: Int)] = [:]
    var highest: UInt64 = 0
    for (id, snapshot) in content {
      for stroke in snapshot.strokes { highest = max(highest, stroke.id.raw) }
      guard let page = pages.first(where: { $0.id == id }) else { continue }
      let file = directory.appendingPathComponent(NotebookPackage.fileName(for: id))
      let empty = snapshot.strokes.isEmpty && snapshot.images.isEmpty
      if empty {
        try? fm.removeItem(at: file)
      } else {
        try NotebookPackage.encodePageFile(page, strokes: snapshot.strokes, images: snapshot.images).write(to: file, options: .atomic)
      }
      newCounts[id] = (snapshot.strokes.count, snapshot.images.count)
      lock.lock()
      if empty { onDisk.remove(id) } else { onDisk.insert(id) }
      lock.unlock()
    }
    lock.lock()
    for (id, count) in newCounts {
      counts[id] = count.strokes
      imageCounts[id] = count.images
      aheadOfManifest.remove(id)
    }
    storedNextID = max(storedNextID, highest + 1)
    let entries = pages.map { NotebookPackage.Entry(page: $0, strokeCount: counts[$0.id] ?? 0, imageCount: imageCounts[$0.id] ?? 0) }
    let nextID = storedNextID
    lock.unlock()
    try NotebookPackage.encodeManifest(entries, nextStrokeID: nextID).write(to: url.appendingPathComponent(NotebookPackage.manifestName), options: .atomic)
  }
}
