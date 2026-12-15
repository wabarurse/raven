import XCTest
@testable import InkCore

/// PDF pages on disk: the single file (version 4, page payload 3) and the notebook directory (version 5), with and without ink and
/// images on the pages, saved through the autosaver, and what an older layout still reads as.
final class PDFStorageTests: XCTestCase {
  var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-pdf-storage-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

  func asset(_ n: UInt8) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  func pdfPage(_ n: UInt8, _ index: Int, size: Vec2 = Vec2(612, 792)) -> Page {
    Page(size: size, background: .pdf(PDFPageRef(asset: asset(n), index: index)))
  }

  /// A template page, three pages of one PDF (one landscape), a page of another PDF far into it, and a custom paper.
  func mixedPages() -> [Page] {
    [
      Page(background: .template(.gridDark)), pdfPage(1, 0), pdfPage(1, 1, size: Vec2(842, 595)), pdfPage(2, 300),
      Page(paper: PaperSpec(fill: RGBA(hex: 0x123456), ruling: .none)),
    ]
  }

  func line(_ store: StrokeStore, _ k: Int) -> Stroke {
    Stroke(id: store.makeStrokeID(), color: InkColor(hex: UInt32(0x304050 + k)), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 20 + Double(k)), radius: 1), to: StrokeNode(Vec2(80, 60), radius: 2)))
  }

  func image(_ id: UInt64) -> ImageItem {
    ImageItem(id: ImageID(id), asset: asset(UInt8(id)), pixelWidth: 800, pixelHeight: 600, center: Vec2(100.5, 200.25), width: 300, angle: 0.5)
  }

  func settle() {
    let main = expectation(description: "main")
    DispatchQueue.main.async { main.fulfill() }
    wait(for: [main], timeout: 5)
  }

  // MARK: The version numbers

  func testThisStepTookTheNextVersionOfEachFormat() {
    XCTAssertEqual(NotebookArchive.versionTemplatesAndImages, 3)
    XCTAssertEqual(NotebookArchive.versionPdfBackgrounds, 4)
    XCTAssertEqual(NotebookArchive.currentVersion, 4)
    XCTAssertEqual(NotebookPackage.versionTemplatesAndImages, 4)
    XCTAssertEqual(NotebookPackage.versionPdfBackgrounds, 5)
    XCTAssertEqual(NotebookPackage.currentVersion, 5)
    XCTAssertEqual(NotebookArchive.pagePayloadVersion, 3)
    XCTAssertEqual(NotebookPackage.pagePayloadVersion(ofPackage: 5), 3)
    XCTAssertEqual(NotebookPackage.pagePayloadVersion(ofPackage: 4), 2)
    XCTAssertEqual(NotebookPackage.pagePayloadVersion(ofPackage: 3), 1, "(3 is decided by looking at the bytes, as before)")
    XCTAssertEqual(NotebookArchive.pagePayloadVersion(ofArchive: 4, templates: true), 3)
    XCTAssertEqual(NotebookArchive.pagePayloadVersion(ofArchive: 3, templates: true), 2)
  }

  // MARK: The single file

  func testPDFPagesRoundTripThroughTheSingleFileExactly() throws {
    let pages = mixedPages()
    let document = Document(pages: pages)
    let store = StrokeStore()
    let ink = (0..<3).map { line(store, $0) }
    store.append(contentsOf: ink, to: pages[1].id)
    let pictures = ImageStore()
    pictures.append([image(5)], to: pages[1].id)
    pictures.append([image(6)], to: pages[3].id)
    let data = NotebookArchive.encode(document: document, strokes: store, images: pictures)
    XCTAssertEqual(data[4], 4)
    let back = try NotebookArchive.decode(data)
    XCTAssertEqual(back.pages, pages)
    XCTAssertEqual(back.pages.map { $0.size }, pages.map { $0.size })
    XCTAssertEqual(back.pages.compactMap { $0.background.pdfPage }, [PDFPageRef(asset: asset(1), index: 0), PDFPageRef(asset: asset(1), index: 1), PDFPageRef(asset: asset(2), index: 300)])
    XCTAssertEqual(back.strokes[pages[1].id], ink, "ink on a PDF page")
    XCTAssertEqual(back.images[pages[1].id], [image(5)], "a picture on a PDF page, over the PDF")
    XCTAssertEqual(back.images[pages[3].id], [image(6)])
    XCTAssertEqual(back.pages[0].background.template, .gridDark, "the other pages are as they were")
    XCTAssertNil(back.pages[4].background.template)
  }

  func testPageIndexesOfAnySizeSurvive() throws {
    for index in [0, 1, 127, 128, 16_383, 16_384, 100_000] {
      let page = pdfPage(9, index)
      let back = try NotebookArchive.decode(NotebookArchive.encode(pages: [page], strokes: StrokeStore()))
      XCTAssertEqual(back.pages.first?.background.pdfPage?.index, index)
    }
  }

  func testANotebookStillWritesNoPDFForOrdinaryPages() throws {
    let document = Document(pageCount: 3)
    let back = try NotebookArchive.decode(NotebookArchive.encode(document: document, strokes: StrokeStore()))
    XCTAssertEqual(back.pages, document.pages)
    XCTAssertTrue(back.pages.allSatisfy { !$0.background.isPDF })
  }

  func testAPDFReferenceCutShortOrAbsurdIsDamageNotAPage() throws {
    // A version 4 single file whose one page says "PDF" and then stops, or names a page index no PDF has.
    func file(_ tail: (inout ByteWriter) -> Void) -> Data {
      var payload = ByteWriter()
      payload.bytes(Data(repeating: 1, count: 16))
      payload.f64(612); payload.f64(792)
      payload.u32(InkColor(hex: 0xFFFFFF).packed)
      payload.u8(0)
      tail(&payload)
      var w = ByteWriter()
      w.bytes(NotebookArchive.magic); w.u16(4); w.u16(0); w.u32(1)
      NotebookArchive.writeString(PageTemplate.gridDark.string, to: &w)
      w.u32(UInt32(payload.data.count)); w.bytes(payload.data)
      w.u32(CRC32.checksum(w.data))
      return w.data
    }
    XCTAssertNoThrow(try NotebookArchive.decode(file { $0.u8(0); $0.varint(0) }), "(the fixture itself is a good page)")
    XCTAssertThrowsError(try NotebookArchive.decode(file { $0.u8(2); $0.bytes(Data(repeating: 3, count: 10)) }), "10 of 32 asset bytes")
    XCTAssertThrowsError(try NotebookArchive.decode(file { $0.u8(2); $0.bytes(Data(repeating: 3, count: 32)); $0.varint(1 << 40) })) {
      XCTAssertEqual($0 as? NotebookArchive.Failure, .corrupt("pdf page index"))
    }
  }

  func testAVersion3FileStillReadsAndAVersion5FileIsRefused() throws {
    // What the build before this one wrote (version 3: the templates and the images): the same pages, no PDF.
    let pages = [Page(background: .template(.gridDark)), Page(background: .template(.linedLight))]
    var old = NotebookArchive.encode(pages: pages, strokes: StrokeStore())
    old[4] = 3
    var crc = CRC32.checksum(Data(old.prefix(old.count - 4))).littleEndian
    old.replaceSubrange((old.count - 4)..<old.count, with: withUnsafeBytes(of: &crc) { Data($0) })
    XCTAssertEqual(try NotebookArchive.decode(old).pages, pages)
    var newer = old
    newer[4] = UInt8(NotebookArchive.currentVersion + 1)
    XCTAssertThrowsError(try NotebookArchive.decode(newer)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .unsupportedVersion(NotebookArchive.currentVersion + 1)) }
  }

  // MARK: The notebook directory

  func testAPackageHoldsPDFPagesInItsManifestAndGivesThemBackWithTheirInk() throws {
    let pages = mixedPages()
    let store = StrokeStore()
    let ink = (0..<4).map { line(store, $0) }
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { pages })
    try storage.write(
      pages: pages, content: [pages[2].id: NotebookStorage.PageSnapshot(strokes: ink, images: [image(7)])], newPageTemplate: .gridLight)
    let pageFiles = (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent(NotebookPackage.pagesDirectory).path)) ?? []
    XCTAssertEqual(pageFiles, [NotebookPackage.fileName(for: pages[2].id)], "a PDF page with nothing on it has no file: its manifest entry says everything")
    let manifest = try Data(contentsOf: directory.appendingPathComponent(NotebookPackage.manifestName))
    XCTAssertEqual(manifest[4], 5)

    let (again, reopened) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertEqual(reopened, pages)
    XCTAssertEqual(again.newPageTemplate, .gridLight)
    XCTAssertEqual(try again.readStrokes(for: pages[2].id), ink)
    XCTAssertEqual(try again.readImages(for: pages[2].id), [image(7)])
    XCTAssertEqual(try again.readStrokes(for: pages[1].id), [])
    // The page file carries the same background: read alone, it still says which PDF page it is.
    let alone = try NotebookPackage.decodePageFile(Data(contentsOf: directory.appendingPathComponent(NotebookPackage.pagesDirectory).appendingPathComponent(NotebookPackage.fileName(for: pages[2].id))))
    XCTAssertEqual(alone.page, pages[2])
  }

  func testAnImportIsSavedByTheAutosaverAndItsUndoToo() throws {
    let base = [Page(background: .template(.gridDark)), Page(background: .template(.gridDark))]
    let (storage, opened) = try NotebookStorage.open(at: directory, makePages: { base })
    let document = Document(pages: opened)
    let strokes = StrokeStore()
    strokes.attach(source: storage)
    let pictures = ImageStore()
    pictures.attach(source: storage)
    let saver = Autosaver(storage: storage, document: document, store: strokes, images: pictures, delay: 60, maximumDelay: 60)
    let commands = CommandStack(store: strokes)

    let imported = (0..<3).map { pdfPage(4, $0) }
    commands.perform(InsertPagesCommand(document: document, pages: imported, at: 1))
    XCTAssertTrue(saver.hasUnsavedChanges, "inserted pages are an edit of the manifest")
    saver.flush(); saver.waitUntilWritten(); settle()
    var (_, reopened) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertEqual(reopened.map { $0.id }, [opened[0].id] + imported.map { $0.id } + [opened[1].id])
    XCTAssertEqual(reopened[1...3].compactMap { $0.background.pdfPage?.index }, [0, 1, 2])

    // Ink on an imported page, saved: its file holds the page's PDF reference too.
    let stroke = line(strokes, 1)
    commands.perform(AddStrokeCommand(stroke: stroke, page: imported[1].id))
    saver.flush(); saver.waitUntilWritten(); settle()
    (_, reopened) = try NotebookStorage.open(at: directory, makePages: { [] })
    let storage2 = try NotebookStorage.open(at: directory, makePages: { [] }).storage
    XCTAssertEqual(try storage2.readStrokes(for: imported[1].id), [stroke])

    // Undo twice: the ink, then the import. The notebook is as it began.
    XCTAssertTrue(commands.undo())
    XCTAssertTrue(commands.undo())
    saver.flush(); saver.waitUntilWritten(); settle()
    (_, reopened) = try NotebookStorage.open(at: directory, makePages: { [] })
    XCTAssertEqual(reopened.map { $0.id }, opened.map { $0.id })
  }

  func testTheLoadOfAPackageAndOfAFileGiveTheSamePDFPages() throws {
    let pages = mixedPages()
    let store = StrokeStore()
    let document = Document(pages: pages)
    let file = directory.appendingPathExtension("rink")
    defer { try? FileManager.default.removeItem(at: file) }
    try NotebookFile.save(document: document, strokes: store, to: file)
    let (storage, _) = try NotebookStorage.open(at: directory, makePages: { pages })
    try storage.write(pages: pages, strokes: [:])
    XCTAssertEqual(try NotebookFile.load(from: file).pages, try NotebookFile.load(from: directory).pages)
    XCTAssertEqual(try NotebookFile.load(from: file).pages, pages)
  }
}
