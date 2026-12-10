import XCTest
@testable import InkCore

/// The notebook formats' version history. Two changes were both numbered 2 (the single file) and 3 (the notebook directory) in their own
/// PRs: the page templates (step 1's owner feedback, PRs 2-5) and the images (step 6). Step 7 (PDF pages) added archive 4 / package 5, and the
/// build reads every one of them (`PDFStorageTests` has the PDF side); the merged build of 6 wrote archive 3 / package 4; these tests write each older layout by hand and read it back:
///
///     single file  1   papers only                     -> pages with a template's paper are that template, no new-page template
///                  2   templates (header string, payload 2)
///                  2'  images (payload 1 + tag 2)      -> no templates (papers recognised as in 1), no new-page template
///                  3   both
///     directory    2   papers only (PRs 3-5 first)     -> as single file 1
///                  3   templates (manifest string, payload 2)
///                  3'  images (image counts, payload 1)-> as 2'
///                  4   both
final class StorageVersionTests: XCTestCase {
  var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-versions-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory.appendingPathComponent(NotebookPackage.pagesDirectory), withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

  // MARK: Fixtures

  struct Fixture {
    var pages: [Page]
    var strokes: [PageID: [Stroke]]
    var images: [PageID: [ImageItem]]
  }

  func image(_ id: UInt64) -> ImageItem {
    ImageItem(id: ImageID(id), asset: AssetID(bytes: [UInt8](repeating: UInt8(id), count: 32))!, pixelWidth: 800, pixelHeight: 600, center: Vec2(100.5, 200.25), width: 300, angle: 0.5)
  }

  func line(_ store: StrokeStore, _ k: Int) -> Stroke {
    Stroke(id: store.makeStrokeID(), color: InkColor(hex: UInt32(0x304050 + k)), nodes: StrokeChain.line(from: StrokeNode(Vec2(10, 20 + Double(k)), radius: 1), to: StrokeNode(Vec2(80, 60), radius: 2)))
  }

  /// Four pages: grid dark with ink, blank dark empty, a custom paper with ink, grid dark with ink.
  func fixture(templates: Bool, images: Bool) -> Fixture {
    let store = StrokeStore()
    let odd = PaperSpec(fill: RGBA(hex: 0x123456), ruling: .none)
    let pages = [
      Page(background: .template(.gridDark)), Page(background: .template(.blankDark)), Page(paper: odd), Page(background: .template(.gridDark)),
    ]
    var strokes: [PageID: [Stroke]] = [:]
    var pictures: [PageID: [ImageItem]] = [:]
    for i in [0, 2, 3] { strokes[pages[i].id] = (0..<3).map { line(store, i * 10 + $0) } }
    if images {
      pictures[pages[0].id] = [image(1), image(2)]
      pictures[pages[1].id] = [image(3)]      // an image-only page
    }
    return Fixture(pages: pages, strokes: strokes, images: pictures)
  }

  /// A page payload without the template block (payload version 1: what every build before the templates wrote).
  func payloadV1(_ page: Page, strokes: [Stroke], images: [ImageItem] = []) -> Data {
    var payload = NotebookArchive.encodePage(page, strokes: strokes, images: images)
    var at = 16 + 16 + 4 + 1
    if case .grid = page.paper.ruling { at += 20 }
    let block = payload[at] == 0 ? 1 : 2 + Int(payload[at + 1])
    payload.removeSubrange(at..<(at + block))
    return payload
  }

  func pageFile(version: Int, payload: Data) -> Data {
    var w = ByteWriter()
    w.bytes(Data("RINP".utf8)); w.u16(UInt16(version)); w.u16(0); w.u32(UInt32(payload.count)); w.bytes(payload)
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  // MARK: The single file

  enum ArchiveLayout { case v1, v2Templates, v2Images, v3 }

  func archive(_ layout: ArchiveLayout, _ f: Fixture, newPageTemplate: PageTemplate = .linedLight) -> Data {
    var w = ByteWriter()
    w.bytes(NotebookArchive.magic)
    switch layout {
    case .v1: w.u16(1)
    case .v2Templates, .v2Images: w.u16(2)
    case .v3: w.u16(3)
    }
    w.u16(0)
    w.u32(UInt32(f.pages.count))
    if layout == .v2Templates || layout == .v3 { NotebookArchive.writeString(newPageTemplate.string, to: &w) }
    for page in f.pages {
      let ink = f.strokes[page.id] ?? [], pictures = layout == .v2Templates || layout == .v1 ? [] : (f.images[page.id] ?? [])
      let payload = layout == .v2Templates || layout == .v3 ? NotebookArchive.encodePage(page, strokes: ink, images: pictures) : payloadV1(page, strokes: ink, images: pictures)
      w.u32(UInt32(payload.count)); w.bytes(payload)
    }
    w.u32(CRC32.checksum(w.data))
    return w.data
  }

  func testEveryArchiveVersionReads() throws {
    let f = fixture(templates: true, images: true)
    let strokesOf: (NotebookArchive.Contents) -> [[Stroke]] = { c in f.pages.map { c.strokes[$0.id] ?? [] } }
    let expectedTemplates: [String?] = ["grid-dark", "dark", nil, "grid-dark"]

    // 1: papers only. Recognised templates, no images, no new-page template.
    var c = try NotebookArchive.decode(archive(.v1, f))
    XCTAssertEqual(c.pages.map { $0.background.templateString }, expectedTemplates)
    XCTAssertEqual(c.pages.map { $0.id }, f.pages.map { $0.id })
    XCTAssertEqual(strokesOf(c), f.pages.map { f.strokes[$0.id] ?? [] })
    XCTAssertTrue(c.images.isEmpty)
    XCTAssertNil(c.newPageTemplate)
    XCTAssertEqual(c.pages[2].paper.fill, RGBA(hex: 0x123456))

    // 2 (templates): the header string and the pages' strings are read; no images.
    c = try NotebookArchive.decode(archive(.v2Templates, f))
    XCTAssertEqual(c.pages, f.pages)
    XCTAssertEqual(c.newPageTemplate, .linedLight)
    XCTAssertTrue(c.images.isEmpty)
    XCTAssertEqual(strokesOf(c), f.pages.map { f.strokes[$0.id] ?? [] })

    // 2' (images): told from 2 by having no template string after the page count; the images are read.
    c = try NotebookArchive.decode(archive(.v2Images, f))
    XCTAssertEqual(c.pages.map { $0.background.templateString }, expectedTemplates)
    XCTAssertEqual(c.images, f.images)
    XCTAssertNil(c.newPageTemplate)
    XCTAssertEqual(strokesOf(c), f.pages.map { f.strokes[$0.id] ?? [] })

    // 3: both.
    c = try NotebookArchive.decode(archive(.v3, f))
    XCTAssertEqual(c.pages, f.pages)
    XCTAssertEqual(c.images, f.images)
    XCTAssertEqual(c.newPageTemplate, .linedLight)
    XCTAssertEqual(strokesOf(c), f.pages.map { f.strokes[$0.id] ?? [] })
  }

  func testTheCurrentArchiveWritesTheCurrentVersionAndRoundTripsEveryTemplateAndImages() throws {
    let f = fixture(templates: true, images: true)
    let document = Document(pages: f.pages)
    document.newPageTemplate = .blankLight
    let strokes = StrokeStore()
    for (id, list) in f.strokes { strokes.append(contentsOf: list, to: id) }
    let pictures = ImageStore()
    for (id, list) in f.images { pictures.append(list, to: id) }
    let data = NotebookArchive.encode(document: document, strokes: strokes, images: pictures)
    XCTAssertEqual(data[4], UInt8(NotebookArchive.currentVersion))
    let back = try NotebookArchive.decode(data)
    XCTAssertEqual(back.pages, f.pages)
    XCTAssertEqual(back.images, f.images)
    XCTAssertEqual(back.newPageTemplate, .blankLight)
    for template in PageTemplate.all {   // every template, lined included, on a page and as the new-page template
      let doc = Document(pageCount: 2, template: template)
      doc.newPageTemplate = template
      let again = try NotebookArchive.decode(NotebookArchive.encode(document: doc, strokes: StrokeStore()))
      XCTAssertEqual(again.pages, doc.pages, template.string)
      XCTAssertEqual(again.newPageTemplate, template)
    }
  }

  // MARK: The notebook directory

  enum PackageLayout { case v2, v3Templates, v3Images, v4 }

  /// Writes the directory the way each build wrote it: page files only for pages with something on them, then the manifest.
  func writePackage(_ layout: PackageLayout, _ f: Fixture, newPageTemplate: PageTemplate = .linedLight) throws {
    let withTemplates = layout == .v3Templates || layout == .v4
    let withImages = layout == .v3Images || layout == .v4
    let payloadVersion2 = withTemplates
    let pageFileVersion = [PackageLayout.v2: 2, .v3Templates: 3, .v3Images: 3, .v4: 4][layout]!
    var manifest = ByteWriter()
    manifest.bytes(Data("RINM".utf8)); manifest.u16(UInt16(pageFileVersion)); manifest.u16(0)
    manifest.u32(UInt32(f.pages.count)); manifest.u64(100)
    if withTemplates && layout == .v4 || layout == .v3Templates { NotebookArchive.writeString(newPageTemplate.string, to: &manifest) }
    for page in f.pages {
      let ink = f.strokes[page.id] ?? [], pictures = withImages ? (f.images[page.id] ?? []) : []
      if !ink.isEmpty || !pictures.isEmpty {
        let payload = payloadVersion2 ? NotebookArchive.encodePage(page, strokes: ink, images: pictures) : payloadV1(page, strokes: ink, images: pictures)
        try pageFile(version: pageFileVersion, payload: payload).write(to: directory.appendingPathComponent(NotebookPackage.pagesDirectory).appendingPathComponent(NotebookPackage.fileName(for: page.id)))
      }
      let header = payloadVersion2 ? NotebookArchive.encodePage(page, strokes: []) : payloadV1(page, strokes: [])
      manifest.u32(UInt32(ink.count))
      if withImages { manifest.u32(UInt32(pictures.count)) }
      manifest.u32(UInt32(header.count)); manifest.bytes(header)
    }
    manifest.u32(CRC32.checksum(manifest.data))
    try manifest.data.write(to: directory.appendingPathComponent(NotebookPackage.manifestName))
  }

  func testEveryPackageVersionOpens() throws {
    let f = fixture(templates: true, images: true)
    let expectedTemplates: [String?] = ["grid-dark", "dark", nil, "grid-dark"]
    for layout in [PackageLayout.v2, .v3Templates, .v3Images, .v4] {
      try? FileManager.default.removeItem(at: directory)
      try FileManager.default.createDirectory(at: directory.appendingPathComponent(NotebookPackage.pagesDirectory), withIntermediateDirectories: true)
      try writePackage(layout, f)
      let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
      XCTAssertEqual(pages.map { $0.id }, f.pages.map { $0.id }, "\(layout)")
      XCTAssertEqual(pages.map { $0.background.templateString }, expectedTemplates, "\(layout): templates, as stored or recognised")
      XCTAssertEqual(pages[2].paper.fill, RGBA(hex: 0x123456), "\(layout): another paper stays as saved")
      let hasTemplates = layout == .v3Templates || layout == .v4
      let hasImages = layout == .v3Images || layout == .v4
      XCTAssertEqual(storage.newPageTemplate, hasTemplates ? .linedLight : nil, "\(layout): the new-page template")
      for page in f.pages {
        XCTAssertEqual(try storage.readStrokes(for: page.id), f.strokes[page.id] ?? [], "\(layout): strokes of page \(page.id)")
        XCTAssertEqual(try storage.readImages(for: page.id), hasImages ? (f.images[page.id] ?? []) : [], "\(layout): images of page \(page.id)")
      }
      XCTAssertEqual(storage.nextStrokeID, 100, "\(layout)")
      let all = try NotebookStorage.readAll(at: directory)
      XCTAssertEqual(all.newPageTemplate, hasTemplates ? .linedLight : nil, "\(layout)")
    }
  }

  func testTheFirstSaveOfAnOlderPackageWritesTheCurrentVersionAndLosesNothing() throws {
    let f = fixture(templates: true, images: true)
    for layout in [PackageLayout.v2, .v3Templates, .v3Images] {
      try? FileManager.default.removeItem(at: directory)
      try FileManager.default.createDirectory(at: directory.appendingPathComponent(NotebookPackage.pagesDirectory), withIntermediateDirectories: true)
      try writePackage(layout, f)
      let (storage, pages) = try NotebookStorage.open(at: directory, makePages: { [] })
      let document = Document(pages: pages)
      document.newPageTemplate = storage.newPageTemplate ?? .gridDark
      let strokes = StrokeStore()
      strokes.attach(source: storage)
      let pictures = ImageStore()
      pictures.attach(source: storage)
      let saver = Autosaver(storage: storage, document: document, store: strokes, images: pictures, delay: 60, maximumDelay: 60)
      // Switch a template and add an image to page 4: its file is rewritten as version 4, the others stay as they were written.
      document.setTemplate(.gridLight, forPageAt: 1)
      pictures.append([image(9)], to: pages[3].id)
      saver.flush()
      saver.waitUntilWritten()
      let main = expectation(description: "main")
      DispatchQueue.main.async { main.fulfill() }
      wait(for: [main], timeout: 5)

      let manifest = try Data(contentsOf: directory.appendingPathComponent(NotebookPackage.manifestName))
      XCTAssertEqual(manifest[4], UInt8(NotebookPackage.currentVersion), "\(layout)")
      let (again, reopened) = try NotebookStorage.open(at: directory, makePages: { [] })
      XCTAssertEqual(reopened.map { $0.background.templateString }, ["grid-dark", "grid", nil, "grid-dark"], "\(layout)")
      XCTAssertEqual(again.newPageTemplate, .gridLight, "\(layout)")
      for page in f.pages {
        XCTAssertEqual(try again.readStrokes(for: page.id), f.strokes[page.id] ?? [], "\(layout): strokes of page \(page.id)")
      }
      let kept = layout == .v3Images ? (f.images[pages[0].id] ?? []) : []
      XCTAssertEqual(try again.readImages(for: pages[0].id), kept, "\(layout): page 1's images are as before")
      XCTAssertEqual(try again.readImages(for: pages[3].id), [image(9)], "\(layout)")
    }
  }

  func testAVersion3PageFileIsToldApartByItsLayout() throws {
    let store = StrokeStore()
    let ink = (0..<4).map { line(store, $0) }
    let pictures = [image(4)]
    let pages = [Page(background: .template(.gridDark)), Page(paper: PaperSpec(fill: RGBA(hex: 0x445566), ruling: .none)), Page(background: .template(.blankDark))]
    for page in pages {
      for strokes in [ink, []] {
        for images in [pictures, []] where !(strokes.isEmpty && images.isEmpty) {
          let templates = pageFile(version: 3, payload: NotebookArchive.encodePage(page, strokes: strokes, images: []))
          let imageLayout = pageFile(version: 3, payload: payloadV1(page, strokes: strokes, images: images))
          let a = try NotebookPackage.decodePageFileContent(templates, strokes: true, images: true)
          XCTAssertEqual(a.strokes, strokes)
          XCTAssertTrue(a.images.isEmpty)
          XCTAssertEqual(a.page.background, page.background, "the templates' layout: the page's own template")
          let b = try NotebookPackage.decodePageFileContent(imageLayout, strokes: true, images: true)
          XCTAssertEqual(b.strokes, strokes)
          XCTAssertEqual(b.images, images)
        }
      }
    }
  }

  func testNewerVersionsAreRefusedByBothFormats() throws {
    let f = fixture(templates: true, images: false)
    var single = archive(.v3, f)
    single[4] = UInt8(NotebookArchive.currentVersion + 1)
    XCTAssertThrowsError(try NotebookArchive.decode(single)) { XCTAssertEqual($0 as? NotebookArchive.Failure, .unsupportedVersion(NotebookArchive.currentVersion + 1)) }
    var file = NotebookPackage.encodePageFile(f.pages[0], strokes: f.strokes[f.pages[0].id] ?? [])
    file[4] = UInt8(NotebookPackage.currentVersion + 1)
    XCTAssertThrowsError(try NotebookPackage.decodePageFileContent(file, strokes: true, images: false)) {
      XCTAssertEqual($0 as? NotebookArchive.Failure, .unsupportedVersion(NotebookPackage.currentVersion + 1))
    }
  }
}
