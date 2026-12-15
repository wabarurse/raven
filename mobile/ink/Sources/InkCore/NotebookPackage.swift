import Foundation

/// The notebook on disk, generation 2: a directory, one file per page, so a page can be loaded when it
/// is needed and saved when it changes (generation 1, `NotebookArchive`, is one file and is read and
/// written whole: about a second each way for 200 pages of 3 000 strokes, three on an A12X, on the main thread).
///
///     name.inkbook/
///       manifest.rinkm      "RINM"  u16 version(5)  u16 flags(0)  u32 pageCount  u64 nextStrokeID
///                           [version 4+: string newPageTemplate (varint byte count, utf8: the template pages added next get)]
///                           pageCount x ( u32 strokeCount  [version 4+: u32 imageCount]  u32 length  page header[length] )
///                           u32 CRC-32 of every byte before it
///       pages/<uuid>.rinkp  "RINP"  u16 version(5)  u16 flags(0)  u32 length  payload[length]  u32 CRC-32 of every byte before it
///       assets/<sha-256>.img  the bytes of one image exactly as imported (JPEG, PNG or HEIC), or of one imported PDF (ink step 7: the whole file,
///                           which pages refer to by this name and their index in it), named by their SHA-256, written once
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
/// Version history (two changes both numbered 3 in their own PRs, merged into 4):
///   2.  PRs 3-5 before the page templates: page payload version 1 (no template strings), no images, no new-page template.
///   3.  "templates" (step 1's owner feedback, PRs 3-5): the manifest holds the new-page template string, page payload version 2
///       (a template string per page, the lined ruling). No images.
///   3'. "images" (ink step 6's own, before this merge): the images in a page file (tag 2) and their count in each manifest entry; page
///       payload version 1. No templates.
///   4.  both: new-page template string, image counts, page payload version 2 with extensions 1 and 2.
///   5.  PDF pages (ink step 7): page payload version 3 (the background kind byte: a PDF page refers to its asset and page index). The
///       manifest and the page files are laid out as in 4; only the header and payload inside them changed. What this build writes.
/// A version 3 manifest is the templates' when a canonical template string follows its next stroke id, else the images'. A version 3
/// page file is read as payload version 2 first, strictly (every byte accounted for, a canonical template string), then as 1. A version 2
/// package's pages whose paper is exactly blank dark or grid dark (all it wrote) come back as that template (`PageTemplate.matching`),
/// any other as a custom paper as saved. A manifest without the new-page template (2, 3') gives nil: the app's default applies.
/// The page's template is authoritative in the MANIFEST: a page file keeps the header it was written with.
public enum NotebookPackage {
  /// Package version 4 = the page templates AND the images (ink steps 1-feedback and 6, merged).
  public static let versionTemplatesAndImages = 4
  /// Package version 5 = PDF pages (ink step 7). The next change takes 6.
  public static let versionPdfBackgrounds = 5
  public static let currentVersion = versionPdfBackgrounds
  /// The page payload version of a manifest or page file of `version` (3: see above, told apart by looking).
  static func pagePayloadVersion(ofPackage version: Int) -> Int { version >= versionPdfBackgrounds ? 3 : (version >= 4 ? 2 : 1) }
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
  /// The same name in lower case: what a build before the canonical name was fixed wrote for a page downloaded from the server (the server's ids are lower
  /// case). A file system that tells the cases apart (the simulator's) does not find the page by `fileName`, so a read falls back to this one.
  public static func lowercaseFileName(for id: PageID) -> String { fileName(for: id).lowercased() }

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
      w.u32(UInt32(entry.imageCount))
      w.u32(UInt32(header.count))
      w.bytes(header)
    }
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  public static func decodeManifest(_ data: Data) throws -> [Entry] { try decodeManifestWithIDs(data).entries }

  /// The entries, the next free stroke id and the new-page template (nil when the manifest holds none: versions 2 and 3').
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
    // The layout (see the version history): templates and image counts, one without the other, or neither.
    let templates = version >= 4 || (version == 3 && NotebookArchive.hasTemplateString(in: data, at: r.offset))
    let imageCounts = version >= 4 || (version == 3 && !templates)
    let payloadVersion = version >= versionPdfBackgrounds ? pagePayloadVersion(ofPackage: version) : (templates ? 2 : 1)
    let newPageTemplate = templates ? PageTemplate(string: try NotebookArchive.readString(&r)) : nil
    guard count <= r.remaining / 8 else { throw NotebookArchive.Failure.corrupt("page count \(count) is larger than the file") }
    var entries: [Entry] = []
    for _ in 0..<count {
      let strokeCount = Int(try r.u32())
      let imageCount = imageCounts ? Int(try r.u32()) : 0
      let length = Int(try r.u32())
      guard length <= r.remaining - 4 else { throw NotebookArchive.Failure.truncated }
      var header = ByteReader(try r.bytes(length))
      let (page, _) = try NotebookArchive.decodePage(&header, payloadVersion: payloadVersion)
      entries.append(Entry(page: page, strokeCount: strokeCount, imageCount: imageCount))
    }
    guard r.remaining == 4 else { throw NotebookArchive.Failure.corrupt("stray bytes after the last page") }
    return (entries, nextStrokeID, newPageTemplate)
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
    let bytes = try r.bytes(length)
    switch version {
    case 2:
      var payload = ByteReader(bytes)
      return try NotebookArchive.decodePageContent(&payload, strokes: strokes, images: images, payloadVersion: 1)
    case 3:
      // Written by either 3: as payload version 2 if that parses to the last byte, else as 1.
      var attempt = ByteReader(bytes)
      if let decoded = try? NotebookArchive.decodePageContent(&attempt, strokes: strokes, images: images, payloadVersion: 2, strict: true) { return decoded }
      var payload = ByteReader(bytes)
      return try NotebookArchive.decodePageContent(&payload, strokes: strokes, images: images, payloadVersion: 1)
    default:
      // 4: payload version 2; 5: payload version 3.
      var payload = ByteReader(bytes)
      return try NotebookArchive.decodePageContent(&payload, strokes: strokes, images: images, payloadVersion: pagePayloadVersion(ofPackage: version))
    }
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
    var images: [PageID: [ImageItem]] = [:]
    for page in pages {
      let list = try storage.readStrokes(for: page.id)
      if !list.isEmpty { strokes[page.id] = list }
      let pictures = try storage.readImages(for: page.id)
      if !pictures.isEmpty { images[page.id] = pictures }
    }
    return NotebookArchive.Contents(pages: pages, strokes: strokes, images: images, newPageTemplate: storage.newPageTemplate)
  }

  init(url: URL, entries: [NotebookPackage.Entry], nextStrokeID: UInt64 = 1, newPageTemplate: PageTemplate? = nil) {
    self.url = url
    storedNextID = max(nextStrokeID, 1)
    storedNewPageTemplate = newPageTemplate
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
  private var storedNewPageTemplate: PageTemplate?

  /// The template of pages added next, as the manifest has it; nil if the notebook was written before
  /// the manifest kept one (the app then uses its default).
  public var newPageTemplate: PageTemplate? {
    lock.lock(); defer { lock.unlock() }
    return storedNewPageTemplate
  }
  /// True when this open created the notebook (there was none): launch flags that fill or decorate a notebook apply
  /// to a new one only, never to one the owner has been writing in.
  public private(set) var wasCreated = false

  public var nextStrokeID: UInt64 {
    lock.lock(); defer { lock.unlock() }
    return storedNextID
  }

  /// The page's file: by its canonical name, else by the lower case one a page downloaded by an older build has; nil when the page has no file.
  private func pageFile(for page: PageID) -> URL? {
    let directory = url.appendingPathComponent(NotebookPackage.pagesDirectory)
    for name in [NotebookPackage.fileName(for: page), NotebookPackage.lowercaseFileName(for: page)] {
      let file = directory.appendingPathComponent(name)
      if FileManager.default.fileExists(atPath: file.path) { return file }
    }
    return nil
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
    guard let file = pageFile(for: page) else { return [] }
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
    guard let file = pageFile(for: page) else { return [] }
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
  public func write(pages: [Page], strokes: [PageID: [Stroke]], newPageTemplate: PageTemplate? = nil) throws {
    try write(pages: pages, content: strokes.mapValues { PageSnapshot(strokes: $0) }, newPageTemplate: newPageTemplate)
  }

  /// The same with each page's images too: a page with neither strokes nor images has no file.
  /// `newPageTemplate` (nil: keep the one the notebook has, the default if none) goes into the manifest.
  public func write(pages: [Page], content: [PageID: PageSnapshot], newPageTemplate: PageTemplate? = nil) throws {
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
        try? fm.removeItem(at: directory.appendingPathComponent(NotebookPackage.lowercaseFileName(for: id)))
      } else {
        try NotebookPackage.encodePageFile(page, strokes: snapshot.strokes, images: snapshot.images).write(to: file, options: .atomic)
        // A lower case twin of the page's file (an older download's, on a file system that tells the cases apart) is the older version of it: it goes, so the
        // page is listed once. Only when both names are really there (on a file system that does not tell them apart the one entry is the file just written).
        let names = Set((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
        let twin = NotebookPackage.lowercaseFileName(for: id)
        if twin != file.lastPathComponent, names.contains(twin), names.contains(file.lastPathComponent) { try? fm.removeItem(at: directory.appendingPathComponent(twin)) }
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
    if let newPageTemplate { storedNewPageTemplate = newPageTemplate }
    let template = storedNewPageTemplate ?? .gridDark
    let entries = pages.map { NotebookPackage.Entry(page: $0, strokeCount: counts[$0.id] ?? 0, imageCount: imageCounts[$0.id] ?? 0) }
    let nextID = storedNextID
    lock.unlock()
    try NotebookPackage.encodeManifest(entries, nextStrokeID: nextID, newPageTemplate: template).write(to: url.appendingPathComponent(NotebookPackage.manifestName), options: .atomic)
    // The files of pages the manifest no longer lists (deleted pages) go last: a crash before this leaves a stray file the next save removes.
    // An undone deletion writes the page's file again (the autosave marks pages that come back as changed).
    let listed = Set(pages.map { $0.id })
    lock.lock()
    let strays = onDisk.filter { !listed.contains($0) }
    for id in strays { onDisk.remove(id); counts[id] = nil; imageCounts[id] = nil; aheadOfManifest.remove(id) }
    lock.unlock()
    for id in strays {
      try? fm.removeItem(at: directory.appendingPathComponent(NotebookPackage.fileName(for: id)))
      try? fm.removeItem(at: directory.appendingPathComponent(NotebookPackage.lowercaseFileName(for: id)))
    }
  }
}
