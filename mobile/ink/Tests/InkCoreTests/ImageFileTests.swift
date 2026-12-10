import XCTest
@testable import InkCore

/// Images in the notebook file: the page payload's tag 2, the version 3 package (manifest counts, page files, assets), notebooks
/// saved by earlier builds read unchanged, damage and newer versions are refused, autosave and lazy loading keep the images.
final class ImageFileTests: XCTestCase {
  var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-images-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

  func asset(_ n: UInt8) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  func image(_ id: UInt64, x: Double = 120.5, angle: Double = 0.25, n: UInt8 = 1) -> ImageItem {
    ImageItem(id: ImageID(id), asset: asset(n), pixelWidth: 4032, pixelHeight: 3024, center: Vec2(x, 300.125), width: 357.0625, angle: angle)
  }

  func strokes(_ store: StrokeStore, count: Int = 5) -> [Stroke] {
    (0..<count).map { k in
      Stroke(id: store.makeStrokeID(), color: InkColor(hex: UInt32(0x102030 + k)), nodes: StrokeChain.line(from: StrokeNode(Vec2(10 + Double(k), 20), radius: 1), to: StrokeNode(Vec2(90, 60 + Double(k)), radius: 2)))
    }
  }

  func pageFileURL(_ page: Page) -> URL {
    directory.appendingPathComponent(NotebookPackage.pagesDirectory).appendingPathComponent(NotebookPackage.fileName(for: page.id))
  }

  // MARK: The payload

  func testAPageWithStrokesAndImagesRoundTripsBitForBit() throws {
    // A template page: a custom paper stores its colours as 8-bit channels, so `Page()`'s grid line alpha (0.17) comes back as 43/255.
    let page = Page(background: .template(.gridDark))
    let store = StrokeStore()
    let ink = strokes(store)
    let pictures = [image(11), image(12, x: 99.999, angle: -3.0, n: 2)]
    let file = NotebookPackage.encodePageFile(page, strokes: ink, images: pictures)
    let both = try NotebookPackage.decodePageFileContent(file, strokes: true, images: true)
    XCTAssertEqual(both.page, page)
    XCTAssertEqual(both.strokes, ink)
    XCTAssertEqual(both.images, pictures, "centre, width and angle are Doubles written bit for bit")
    XCTAssertEqual(NotebookPackage.encodePageFile(both.page, strokes: both.strokes, images: both.images), file, "and it re-saves to the same bytes")
  }

  func testEachReaderTakesOnlyWhatItWants() throws {
    let page = Page()
    let store = StrokeStore()
    let ink = strokes(store)
    let pictures = [image(11)]
    let file = NotebookPackage.encodePageFile(page, strokes: ink, images: pictures)
    let inkOnly = try NotebookPackage.decodePageFileContent(file, strokes: true, images: false)
    XCTAssertEqual(inkOnly.strokes, ink)
    XCTAssertTrue(inkOnly.images.isEmpty)
    let imagesOnly = try NotebookPackage.decodePageFileContent(file, strokes: false, images: true)
    XCTAssertTrue(imagesOnly.strokes.isEmpty)
    XCTAssertEqual(imagesOnly.images, pictures)
    XCTAssertEqual(try NotebookPackage.decodePageFile(file).strokes, ink, "the stroke-only entry point of earlier steps")
  }

  func testGroupsAndImagesLiveSideBySide() throws {
    let page = Page()
    let store = StrokeStore()
    var ink = strokes(store, count: 3)
    ink[1] = ink[1].piece(id: StrokeID(900), nodes: ink[1].nodes)   // a piece: its group is another stroke's id
    let file = NotebookPackage.encodePageFile(page, strokes: ink, images: [image(5)])
    let back = try NotebookPackage.decodePageFileContent(file, strokes: true, images: true)
    XCTAssertEqual(back.strokes.map { $0.group }, ink.map { $0.group })
    XCTAssertEqual(back.images, [image(5)])
    let imagesOnly = try NotebookPackage.decodePageFileContent(file, strokes: false, images: true)
    XCTAssertEqual(imagesOnly.images, [image(5)], "skipping the strokes' columns and the groups finds the images")
  }

  func testAPageWithImagesOnlyHasTheirsRightAfterItsEmptyStrokeCount() throws {
    let page = Page()
    let file = NotebookPackage.encodePageFile(page, strokes: [], images: [image(5), image(6)])
    let back = try NotebookPackage.decodePageFileContent(file, strokes: true, images: true)
    XCTAssertTrue(back.strokes.isEmpty)
    XCTAssertEqual(back.images.map { $0.id.raw }, [5, 6])
  }

  // MARK: Earlier builds' files

  /// A page payload as the PR 3-5 builds wrote it before the page templates (payload version 1): `encodePage`'s without the template block.
  func legacyPayload(_ page: Page, strokes: [Stroke], images: [ImageItem] = []) -> Data {
    var payload = NotebookArchive.encodePage(page, strokes: strokes, images: images)
    var at = 16 + 16 + 4 + 1
    if case .grid = page.paper.ruling { at += 20 } else if case .lined = page.paper.ruling { XCTFail("version 1 has no lined"); }
    let block = payload[at] == 0 ? 1 : 2 + Int(payload[at + 1])
    payload.removeSubrange(at..<(at + block))
    return payload
  }

  /// A page file as the PR 3-5 builds wrote it: version 2, payload version 1 (no template block, no extension for images).
  private func legacyPageFile(_ page: Page, strokes: [Stroke]) -> Data {
    var w = ByteWriter()
    let payload = legacyPayload(page, strokes: strokes)
    w.bytes(Data("RINP".utf8)); w.u16(2); w.u16(0); w.u32(UInt32(payload.count)); w.bytes(payload)
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  func testAVersionTwoPageFileReadsUnchangedAndHasNoImages() throws {
    let page = Page()
    let store = StrokeStore()
    let ink = strokes(store, count: 40)
    let old = legacyPageFile(page, strokes: ink)
    let back = try NotebookPackage.decodePageFileContent(old, strokes: true, images: true)
    XCTAssertEqual(back.strokes, ink)
    XCTAssertTrue(back.images.isEmpty)
    XCTAssertEqual(legacyPageFile(back.page, strokes: back.strokes), old, "it re-encodes to the same bytes in its own version")
    // Its grid dark paper is the template again, and a save writes the current version, which reads back the same.
    XCTAssertEqual(back.page.background.template, .gridDark)
    let upgraded = NotebookPackage.encodePageFile(back.page, strokes: back.strokes)
    XCTAssertEqual(upgraded[4], UInt8(NotebookPackage.currentVersion))
    let again = try NotebookPackage.decodePageFileContent(upgraded, strokes: true, images: true)
    XCTAssertEqual(again.page, back.page)
    XCTAssertEqual(again.strokes, ink)
  }

  func testAVersionTwoNotebookOpensWithItsStrokesAndNoImages() throws {
    let document = Document(pageCount: 3)
    let store = StrokeStore()
    var all: [PageID: [Stroke]] = [:]
    for page in document.pages.prefix(2) { all[page.id] = strokes(store, count: 12); store.append(contentsOf: all[page.id]!, to: page.id) }
    // Write the way PR 5 did: a manifest and page files of version 2.
    try FileManager.default.createDirectory(at: directory.appendingPathComponent(NotebookPackage.pagesDirectory), withIntermediateDirectories: true)
    for page in document.pages.prefix(2) { try legacyPageFile(page, strokes: all[page.id]!).write(to: pageFileURL(page)) }
    var w = ByteWriter()
    w.bytes(Data("RINM".utf8)); w.u16(2); w.u16(0); w.u32(3); w.u64(500)
    for (i, page) in document.pages.enumerated() {
      let header = legacyPayload(page, strokes: [])
      w.u32(UInt32(i < 2 ? 12 : 0)); w.u32(UInt32(header.count)); w.bytes(header)
    }
    w.u32(CRC32.checksum(w.data))
    try w.data.write(to: directory.appendingPathComponent(NotebookPackage.manifestName))

    let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertEqual(pages, document.pages)
    for page in document.pages.prefix(2) {
      XCTAssertEqual(try storage.readStrokes(for: page.id), all[page.id])
      XCTAssertFalse(storage.hasImages(on: page.id), "an old page is not read again for images")
      XCTAssertEqual(try storage.readImages(for: page.id), [])
    }
    // Saving it again upgrades the files and loses nothing.
    let pictureStore = ImageStore()
    pictureStore.attach(source: storage)
    let saver = Autosaver(storage: storage, document: Document(pages: pages), store: { let s = StrokeStore(); s.attach(source: storage); return s }(), images: pictureStore, delay: 0.01, maximumDelay: 0.05)
    pictureStore.append([image(7)], to: pages[0].id)
    saver.flush()
    saver.waitUntilWritten()
    let (again, _) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertEqual(try again.readStrokes(for: pages[0].id), all[pages[0].id], "the strokes of a version 2 page survive the first save with an image")
    XCTAssertEqual(try again.readImages(for: pages[0].id), [image(7)])
    XCTAssertEqual(try again.readStrokes(for: pages[1].id), all[pages[1].id])
  }

  // MARK: The package

  func testTheManifestCarriesImageCountsAndAVersionTwoManifestReadsAsNone() throws {
    let page = Page()
    let data = NotebookPackage.encodeManifest([NotebookPackage.Entry(page: page, strokeCount: 4, imageCount: 2)], nextStrokeID: 9)
    let (entries, next, template) = try NotebookPackage.decodeManifestWithIDs(data)
    XCTAssertEqual(entries.map { $0.strokeCount }, [4])
    XCTAssertEqual(entries.map { $0.imageCount }, [2])
    XCTAssertEqual(entries.map { $0.page.id }, [page.id])
    XCTAssertEqual(next, 9)
    XCTAssertEqual(template, .gridDark, "the manifest keeps the template of pages added next")
    XCTAssertEqual(NotebookPackage.currentVersion, 5, "step 7's PDF pages took 5; images' and templates' 4 is NotebookPackage.versionTemplatesAndImages")
  }

  func testNewerPageFilesAreRefusedAndDamageIsAnError() throws {
    let page = Page()
    var file = NotebookPackage.encodePageFile(page, strokes: [], images: [image(1)])
    var newer = file
    newer[4] = UInt8(NotebookPackage.currentVersion + 1)
    var crc = CRC32.checksum(Data(newer.prefix(newer.count - 4))).littleEndian
    newer.replaceSubrange((newer.count - 4)..<newer.count, with: withUnsafeBytes(of: &crc) { Data($0) })
    XCTAssertThrowsError(try NotebookPackage.decodePageFileContent(newer, strokes: true, images: true)) {
      XCTAssertEqual($0 as? NotebookArchive.Failure, .unsupportedVersion(NotebookPackage.currentVersion + 1))
    }
    file[file.count / 2] ^= 0xFF
    XCTAssertThrowsError(try NotebookPackage.decodePageFileContent(file, strokes: true, images: true)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .checksumMismatch) }
  }

  func testAnImageWithNoSizeOrNoIdentityIsADamagedFile() throws {
    let page = Page()
    var payload = NotebookArchive.encodePage(page, strokes: [])
    var w = ByteWriter()
    w.u8(2); w.varint(1); w.u64(5); w.bytes(Data(repeating: 1, count: 32)); w.varint(0); w.varint(10)
    for _ in 0..<4 { w.f64(1) }
    payload.append(w.data)
    var reader = ByteReader(payload)
    XCTAssertThrowsError(try NotebookArchive.decodePageContent(&reader, strokes: true, images: true))
    var skipping = ByteReader(payload)
    XCTAssertNoThrow(try NotebookArchive.decodePageContent(&skipping, strokes: true, images: false), "a stroke reader never looks at the images")
  }

  func testAnUnknownTagAfterTheImagesIsLeftUnread() throws {
    let page = Page()
    var payload = NotebookArchive.encodePage(page, strokes: [], images: [image(5)])
    payload.append(contentsOf: [77, 1, 2, 3])
    var reader = ByteReader(payload)
    XCTAssertEqual(try NotebookArchive.decodePageContent(&reader, strokes: true, images: true).images, [image(5)])
  }

  // MARK: Storage and autosave

  func testAutosaveKeepsAPagesImagesAcrossARelaunchAndAnImageOnlyPageHasAFile() throws {
    let document = Document(pageCount: 3)
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { document.pages })
    let strokeStore = StrokeStore()
    let images = ImageStore()
    let saver = Autosaver(storage: storage, document: document, store: strokeStore, images: images, delay: 0.01, maximumDelay: 0.05)
    let ink = strokes(strokeStore, count: 6)
    strokeStore.append(contentsOf: ink, to: document.pages[0].id)
    images.append([image(1), image(2, n: 2)], to: document.pages[0].id)
    images.append([image(3)], to: document.pages[1].id)   // a page with an image and no ink
    saver.flush()
    saver.waitUntilWritten()
    XCTAssertTrue(FileManager.default.fileExists(atPath: pageFileURL(document.pages[1]).path), "an image-only page has a file")
    XCTAssertFalse(FileManager.default.fileExists(atPath: pageFileURL(document.pages[2]).path), "an empty one has none")

    let (reopened, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    let lazyStrokes = StrokeStore(), lazyImages = ImageStore()
    lazyStrokes.attach(source: reopened)
    lazyImages.attach(source: reopened)
    XCTAssertEqual(pages.count, 3)
    XCTAssertEqual(lazyImages.count(on: pages[0].id), 0, "nothing is read before the page is asked for")
    lazyImages.ensureLoaded(pages[0].id)
    lazyImages.ensureLoaded(pages[1].id)
    lazyImages.ensureLoaded(pages[2].id)
    XCTAssertEqual(lazyImages.images(on: pages[0].id), [image(1), image(2, n: 2)], "in the order they were stacked")
    XCTAssertEqual(lazyImages.images(on: pages[1].id), [image(3)])
    XCTAssertEqual(lazyImages.count(on: pages[2].id), 0)
    lazyStrokes.ensureLoaded(pages[0].id)
    XCTAssertEqual(lazyStrokes.strokes(on: pages[0].id)?.strokes, ink)

    let all = try NotebookStorage.readAll(at: directory)
    XCTAssertEqual(all.images[pages[0].id]?.count, 2)
    XCTAssertEqual(all.images[pages[1].id]?.count, 1)
  }

  /// A page with ink gets its first picture and the app dies after the page file is written and before the manifest: the manifest still
  /// says strokes > 0, images 0. The picture must be read back, and the next ink edit must not save the page without it.
  func testAnImageAddedToAnInkPageSurvivesACrashBeforeTheManifest() throws {
    let document = Document(pageCount: 2)
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { document.pages })
    let strokeStore = StrokeStore()
    let ink = strokes(strokeStore, count: 4)
    strokeStore.append(contentsOf: ink, to: document.pages[0].id)
    try storage.write(pages: document.pages, content: [document.pages[0].id: .init(strokes: ink)])
    Thread.sleep(forTimeInterval: 0.01)
    try NotebookPackage.encodePageFile(document.pages[0], strokes: ink, images: [image(7)]).write(to: pageFileURL(document.pages[0]), options: .atomic)

    let (reopened, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertTrue(reopened.hasImages(on: pages[0].id), "the page file is newer than the manifest: its images are read")
    XCTAssertFalse(reopened.hasImages(on: pages[1].id))
    let lazyStrokes = StrokeStore(), lazyImages = ImageStore()
    lazyStrokes.attach(source: reopened)
    lazyImages.attach(source: reopened)
    let live = Document(pages: pages)
    let saver = Autosaver(storage: reopened, document: live, store: lazyStrokes, images: lazyImages, delay: 60, maximumDelay: 60)
    lazyStrokes.append(contentsOf: [Stroke(id: lazyStrokes.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: [StrokeNode(x: 5, y: 5, r: 1)])], to: pages[0].id)
    saver.flush()
    saver.waitUntilWritten()
    let all = try NotebookStorage.readAll(at: directory)
    XCTAssertEqual(all.images[pages[0].id], [image(7)], "the next save kept the picture")
    XCTAssertEqual(all.strokes[pages[0].id]?.count, 5)
    // And a normal save leaves no page "ahead": a page whose manifest counts it is read only if the count says so.
    let (again, _) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertTrue(again.hasImages(on: pages[0].id))
    try again.write(pages: pages, content: [pages[0].id: .init(strokes: ink)])
    let (last, _) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertFalse(last.hasImages(on: pages[0].id), "saved without images, counted by the manifest")
  }

  func testDeletingTheLastImageOfAPageRemovesItsFileAndAnEditOfAnotherKindKeepsTheOther() throws {
    let document = Document(pageCount: 2)
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { document.pages })
    let strokeStore = StrokeStore(), images = ImageStore()
    let saver = Autosaver(storage: storage, document: document, store: strokeStore, images: images, delay: 0.01, maximumDelay: 0.05)
    let ink = strokes(strokeStore, count: 4)
    strokeStore.append(contentsOf: ink, to: document.pages[0].id)
    images.append([image(1)], to: document.pages[0].id)
    images.append([image(2)], to: document.pages[1].id)
    saver.flush(); saver.waitUntilWritten()
    // An edit of the strokes alone rewrites the page file with its image kept; an edit of the images alone with its strokes kept.
    strokeStore.remove([ink[0].id], from: document.pages[0].id)
    saver.flush(); saver.waitUntilWritten()
    var read = try NotebookPackage.decodePageFileContent(Data(contentsOf: pageFileURL(document.pages[0])), strokes: true, images: true)
    XCTAssertEqual(read.strokes.count, 3)
    XCTAssertEqual(read.images, [image(1)])
    images.remove([ImageID(1)], from: document.pages[0].id)
    saver.flush(); saver.waitUntilWritten()
    read = try NotebookPackage.decodePageFileContent(Data(contentsOf: pageFileURL(document.pages[0])), strokes: true, images: true)
    XCTAssertEqual(read.strokes.count, 3)
    XCTAssertTrue(read.images.isEmpty)
    images.remove([ImageID(2)], from: document.pages[1].id)
    saver.flush(); saver.waitUntilWritten()
    XCTAssertFalse(FileManager.default.fileExists(atPath: pageFileURL(document.pages[1]).path), "no strokes and no images: no file")
  }

  func testAnImageEditOnAPageWhoseStrokesAreNotReadYetNeverErasesThem() throws {
    let document = Document(pageCount: 1)
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { document.pages })
    let seed = StrokeStore()
    let ink = strokes(seed, count: 8)
    try storage.write(pages: document.pages, strokes: [document.pages[0].id: ink])

    let (reopened, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
    let lazyStrokes = StrokeStore(), lazyImages = ImageStore()
    lazyStrokes.attach(source: reopened)
    lazyImages.attach(source: reopened)
    let saver = Autosaver(storage: reopened, document: Document(pages: pages), store: lazyStrokes, images: lazyImages, delay: 0.01, maximumDelay: 0.05)
    lazyImages.append([image(1)], to: pages[0].id)   // the strokes of this page are still on disk only
    saver.flush(); saver.waitUntilWritten()
    let back = try NotebookPackage.decodePageFileContent(Data(contentsOf: pageFileURL(pages[0])), strokes: true, images: true)
    XCTAssertEqual(back.strokes, ink, "the page's ink was read before the page was saved")
    XCTAssertEqual(back.images, [image(1)])
  }

  func testTheWholeFileGenerationOneSaveAlsoCarriesImages() throws {
    let document = Document(pageCount: 2)
    let strokeStore = StrokeStore(), images = ImageStore()
    strokeStore.append(contentsOf: strokes(strokeStore, count: 3), to: document.pages[0].id)
    images.append([image(1), image(2)], to: document.pages[1].id)
    let data = NotebookArchive.encode(document: document, strokes: strokeStore, images: images)
    let contents = try NotebookArchive.decode(data)
    XCTAssertEqual(contents.images[document.pages[1].id]?.map { $0.id.raw }, [1, 2])
    let freshStrokes = StrokeStore(), freshImages = ImageStore()
    contents.apply(to: Document(pageCount: 1), strokes: freshStrokes, images: freshImages)
    XCTAssertEqual(freshImages.totalCount, 2)
    // The same bytes under the previous single-file version (its page payload is laid out the same for template pages) still read: the
    // version gates what a reader refuses and which payload layout it expects, not the extensions. (Version 1's payload has no
    // background byte, so these bytes are not a version 1 file.)
    var old = data
    old[4] = UInt8(NotebookArchive.versionTemplatesAndImages)
    let patched = Data(old.prefix(old.count - 4))
    var crc = CRC32.checksum(patched).littleEndian
    old.replaceSubrange((old.count - 4)..<old.count, with: withUnsafeBytes(of: &crc) { Data($0) })
    XCTAssertNoThrow(try NotebookArchive.decode(old), "the format version only gates what a reader refuses")
  }

  // MARK: Assets

  func testTheSamePictureIsStoredOnceUnderItsHashAndAVerifiedOnRead() throws {
    let store = DirectoryAssetStore(notebook: directory)
    let bytes = Data((0..<2000).map { UInt8($0 % 251) })
    let a = try store.put(bytes)
    let b = try store.put(bytes)
    XCTAssertEqual(a, b)
    XCTAssertEqual(store.statistics, AssetStatistics(files: 1, bytes: 2000))
    XCTAssertEqual(try store.data(for: a), bytes)
    XCTAssertTrue(store.contains(a))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("assets").path), [a.hex + ".img"])

    // A new open of the directory knows the file; a damaged file is refused by name, not read as an image.
    let reopened = DirectoryAssetStore(notebook: directory)
    XCTAssertTrue(reopened.contains(a))
    XCTAssertEqual(reopened.statistics.files, 1)
    try Data("garbage".utf8).write(to: reopened.fileURL(for: a))
    XCTAssertThrowsError(try reopened.data(for: a)) { XCTAssertEqual($0 as? AssetFailure, .damaged(a.hex)) }
    XCTAssertThrowsError(try reopened.data(for: AssetHash.id(of: Data("never stored".utf8)))) {
      XCTAssertEqual(($0 as? AssetFailure).map { "\($0)" }?.hasPrefix("the image file"), true)
    }
  }

  func testTheMemoryStoreDedupsToo() throws {
    let store = MemoryAssetStore()
    let a = try store.put(Data("one".utf8)), b = try store.put(Data("one".utf8)), c = try store.put(Data("two".utf8))
    XCTAssertEqual(a, b)
    XCTAssertNotEqual(a, c)
    XCTAssertEqual(store.statistics, AssetStatistics(files: 2, bytes: 6))
    XCTAssertEqual(try store.data(for: c), Data("two".utf8))
  }
}
