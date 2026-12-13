import XCTest
import InkRender
import ImageIO
import CoreGraphics
import InkCore
@testable import InkLibrary

/// Two devices against the REAL Go server (backend/cmd/api on a throwaway Postgres + MinIO): `npm run test:ravenink:sync` starts the stack and sets
/// RAVEN_REAL_API (a loopback URL) and RAVEN_REAL_API_TOKEN. Without them these tests are skipped, so `swift test` never needs a server and never
/// reaches one that is not the run's own.
final class RealServerTests: XCTestCase {
  var url: String!
  var token: String!

  override func setUpWithError() throws {
    let env = ProcessInfo.processInfo.environment
    guard let url = env["RAVEN_REAL_API"], let token = env["RAVEN_REAL_API_TOKEN"] else { throw XCTSkip("RAVEN_REAL_API is not set") }
    guard let host = URL(string: url)?.host, host == "127.0.0.1" || host == "localhost" else { throw XCTSkip("the real-server run is for a loopback server only") }
    self.url = url
    self.token = token
  }

  func device(clock: TestClock = TestClock(), token: String? = nil) throws -> Device {
    try Device(server: URLSessionTransport(), address: url, clock: clock, token: token ?? self.token)
  }

  func testTwoDevicesRoundTripThroughTheRealServer() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock: clock), b = try device(clock: clock)

    // A makes a notebook with ink and sends it; B receives it, bytes and all.
    let made = try a.library.create(title: "Real server", template: .gridDark)
    try writeStroke(into: a.library.packageURL(made.id))
    clock.tick()
    a.library.noteSaved(made.id, summary: NotebookSummary(pages: try NotebookStorage.readAll(at: a.library.packageURL(made.id)).pages))
    let sent = try await a.sync()
    XCTAssertEqual(sent.pushed, 1)
    let got = try await b.sync()
    XCTAssertGreaterThanOrEqual(got.pulled, 1, "(the server is shared by the tests of this run: other notebooks may arrive too)")
    XCTAssertEqual(b.library.record(made.id)?.title, "Real server")
    XCTAssertEqual(try strokeCount(in: b.library.packageURL(made.id)), 1)

    // A rename travels; a later edit on B wins over an earlier one on A, which is kept as a copy on A.
    clock.tick()
    a.library.rename(made.id, to: "A first")
    clock.tick(30)
    b.library.rename(made.id, to: "B later")
    _ = try await a.sync()
    let b2 = try await b.sync()
    XCTAssertEqual(b2.notices.map { $0.kind }, [.keptThisDevice])
    let a2 = try await a.sync()
    XCTAssertEqual(a.library.record(made.id)?.title, "B later")
    XCTAssertGreaterThanOrEqual(a2.pulled, 1)

    // Delete on B reaches A.
    clock.tick(30)
    b.library.delete(made.id)
    _ = try await b.sync()
    let a3 = try await a.sync()
    XCTAssertGreaterThanOrEqual(a3.removed, 1)
    XCTAssertNil(a.library.record(made.id))
  }

  func testTheServerRefusesAWrongToken() async throws {
    let wrong = try device(token: "not-the-token")
    _ = try wrong.library.create(template: .gridDark)
    do { _ = try await wrong.sync(); XCTFail("must be refused") } catch { XCTAssertEqual(error as? ApiFailure, .unauthorized) }
  }

  func testALargeAssetAndAPDFSizedBlobGoUp() async throws {
    let a = try device(), b = try device()
    let made = try a.library.create(title: "Assets", template: .gridDark)
    // An asset is a file named by its hash: a few MB of bytes.
    let bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let assets = DirectoryAssetStore(notebook: a.library.packageURL(made.id))
    _ = try FileManager.default.createDirectory(at: a.library.packageURL(made.id).appendingPathComponent("assets"), withIntermediateDirectories: true)
    let id = try assets.put(bytes)
    a.clock.tick()
    a.library.noteSaved(made.id, summary: NotebookSummary(pageCount: 1, coverTone: .dark, hasPDF: false))
    _ = try await a.sync()
    _ = try await b.sync()
    let copy = DirectoryAssetStore(notebook: b.library.packageURL(made.id))
    XCTAssertEqual(try copy.data(for: id), bytes)
  }

  /// The edits the app makes outside the pen (a picture pasted from another app, the lasso moving it, the two-finger double tap's undo) go
  /// through the engine's CommandStack, so the autosave writes them and the app's onSaved (`AppModel`: `library.noteSaved`) marks the
  /// notebook for the sync. Here the engine's objects run headless over a library package, wired as `InkNotebookContext` and
  /// `ImageInsertionController` wire them, and the other device must see each state: the picture and its bytes, then it moved, then gone.
  @MainActor
  func testAPastedPictureItsMoveAndAnUndoReachTheOtherDeviceThroughTheRealServer() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock: clock), b = try device(clock: clock)
    let made = try a.library.create(title: "Picture edits", template: .gridDark)
    _ = try await a.sync()
    XCTAssertEqual(a.library.record(made.id)?.sync.dirty, false)

    let editor = try HeadlessEditor(package: a.library.packageURL(made.id))
    editor.onSaved = { a.library.noteSaved(made.id, summary: NotebookSummary(pages: editor.document.pages)) }
    let picture = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
    let frame = try XCTUnwrap(editor.layout.frames.first)

    // Paste: a picture another app copied (the app's "paste" with no ink of its own on the clipboard).
    editor.clipboard.foregroundImage(picture)
    XCTAssertTrue(editor.selection.paste(at: frame.rect.origin + Vec2(200, 200)))
    clock.tick()
    try await editor.save()
    XCTAssertEqual(a.library.record(made.id)?.sync.dirty, true, "a pasted picture marks the notebook for the sync")
    _ = try await a.sync()
    _ = try await b.sync()
    var seen = try NotebookStorage.readAll(at: b.library.packageURL(made.id)).images.values.flatMap { $0 }
    XCTAssertEqual(seen.count, 1)
    let asset = try XCTUnwrap(seen.first?.asset)
    XCTAssertEqual(try DirectoryAssetStore(notebook: b.library.packageURL(made.id)).data(for: asset), picture, "the picture's bytes arrive")
    let placed = try XCTUnwrap(seen.first?.center)

    // The lasso moves it (one command), the sync carries the new place.
    editor.selection.beginDrag()
    editor.selection.updateDrag(.translation(Vec2(40, 30)))
    editor.selection.endDrag(name: "move")
    editor.selection.flush()
    clock.tick()
    try await editor.save()
    XCTAssertEqual(a.library.record(made.id)?.sync.dirty, true)
    _ = try await a.sync()
    _ = try await b.sync()
    seen = try NotebookStorage.readAll(at: b.library.packageURL(made.id)).images.values.flatMap { $0 }
    XCTAssertEqual(seen.first.map { $0.center - placed }, Vec2(40, 30))

    // A crop (the hold menu's Crop, Done): the page file carries it (item tag 3) and the other device shows the same part of the picture.
    XCTAssertTrue(editor.selection.beginCrop())
    editor.selection.updateCrop(CropRect(x0: 0.1, y0: 0.2, x1: 0.7, y1: 0.9))
    XCTAssertTrue(editor.selection.commitCrop())
    clock.tick()
    try await editor.save()
    XCTAssertEqual(a.library.record(made.id)?.sync.dirty, true, "a crop marks the notebook for the sync")
    _ = try await a.sync()
    _ = try await b.sync()
    seen = try NotebookStorage.readAll(at: b.library.packageURL(made.id)).images.values.flatMap { $0 }
    let crop = try XCTUnwrap(seen.first?.crop)
    XCTAssertEqual(crop.x0, 0.1, accuracy: 1e-9)
    XCTAssertEqual(crop.y1, 0.9, accuracy: 1e-9)
    editor.commands.undo()   // the crop

    // Two fingers tap twice: undo, twice (the move, then the paste). The other device ends with no picture.
    editor.commands.undo()
    editor.commands.undo()
    clock.tick()
    try await editor.save()
    XCTAssertEqual(a.library.record(made.id)?.sync.dirty, true, "an undo marks the notebook for the sync")
    let sent = try await a.sync()
    XCTAssertEqual(sent.pushed, 1)
    _ = try await b.sync()
    seen = try NotebookStorage.readAll(at: b.library.packageURL(made.id)).images.values.flatMap { $0 }
    XCTAssertTrue(seen.isEmpty, "the undone picture is gone on the other device too")
    XCTAssertEqual(a.library.record(made.id)?.sync.dirty, false)
  }

  func testAScannedPageTravelsWithItsNotebookThroughTheRealServer() async throws {
    let a = try device(), b = try device()
    let (record, asset, pdf) = try makeScanNotebook(on: a)
    _ = try await a.sync()
    _ = try await b.sync()
    let read = try NotebookStorage.readAll(at: b.library.packageURL(record.id))
    XCTAssertEqual(read.pages[1].background.pdfPage?.asset, asset, "page 2 is the scanned page")
    XCTAssertEqual(try DirectoryAssetStore(notebook: b.library.packageURL(record.id)).data(for: asset), pdf)
    XCTAssertEqual(b.library.record(record.id)?.hasPDF, true)
  }
}

extension RealServerTests {
  /// The page overview's "Move": a page with a cropped picture and a PDF page go from one notebook to another on device A (the engine's command over the
  /// library's destination, as the app runs it); both notebooks sync, and device B has the pages in the target, with their assets and crop, and not in
  /// the source. Then the move is undone on A and B follows.
  @MainActor
  func testPagesMovedToAnotherNotebookReachTheOtherDeviceWithAssetsAndCrop() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock: clock), b = try device(clock: clock)
    let source = try a.library.create(title: "Move source", template: .gridDark)
    let target = try a.library.create(title: "Move target", template: .gridDark)
    let editor = try HeadlessEditor(package: a.library.packageURL(source.id))
    editor.onSaved = { a.library.noteSaved(source.id, summary: NotebookSummary(pages: editor.document.pages)) }
    let photo = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
    let pdfBytes = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 5) })
    let pdf = try editor.assets.put(pdfBytes)
    // A second page that is a PDF page, then a picture with a crop on page 1.
    editor.commands.perform(AddPageCommand(document: editor.document, page: Page(size: Vec2(300, 400), background: .pdf(PDFPageRef(asset: pdf, index: 0))), at: 1))
    editor.clipboard.foregroundImage(photo)
    let frame = try XCTUnwrap(editor.layout.frames.first)
    XCTAssertTrue(editor.selection.paste(at: frame.rect.origin + Vec2(200, 200)))
    XCTAssertTrue(editor.selection.beginCrop())
    editor.selection.updateCrop(CropRect(x0: 0.2, y0: 0.1, x1: 0.9, y1: 0.7))
    XCTAssertTrue(editor.selection.commitCrop())
    editor.document.addPage()   // a page that stays
    clock.tick()
    try await editor.save()
    _ = try await a.sync()
    _ = try await b.sync()
    let moving = Set(editor.document.pages.prefix(2).map { $0.id })

    // Move: the transfer first (the target's files), then the command (this notebook), then the save, as NotebookViewController.movePages does.
    let destination = NotebookPageDestination(library: a.library, target: .existing(target.id))
    let command = try XCTUnwrap(MovePagesToNotebookCommand(document: editor.document, ids: moving, content: editor.content, assets: editor.assets, destination: destination))
    clock.tick()
    try command.transfer()
    editor.commands.perform(command)
    try await editor.save()
    XCTAssertEqual(a.library.record(source.id)?.sync.dirty, true)
    XCTAssertEqual(a.library.record(target.id)?.sync.dirty, true)
    let sent = try await a.sync()
    XCTAssertEqual(sent.pushed, 2, "both notebooks go up")
    _ = try await b.sync()
    let gotTarget = try NotebookStorage.readAll(at: b.library.packageURL(target.id))
    let gotSource = try NotebookStorage.readAll(at: b.library.packageURL(source.id))
    XCTAssertTrue(moving.isSubset(of: Set(gotTarget.pages.map { $0.id })), "the pages are in the target on B")
    XCTAssertTrue(moving.isDisjoint(with: Set(gotSource.pages.map { $0.id })), "and gone from the source on B")
    XCTAssertEqual(gotSource.pages.count, 1)
    let image = try XCTUnwrap(gotTarget.images.values.flatMap { $0 }.first)
    XCTAssertEqual(image.crop.x0, 0.2, accuracy: 1e-9)
    let targetAssets = DirectoryAssetStore(notebook: b.library.packageURL(target.id))
    XCTAssertEqual(try targetAssets.data(for: image.asset), photo, "the picture's bytes travelled with the page")
    XCTAssertEqual(try targetAssets.data(for: pdf), pdfBytes, "and the PDF's")

    // Undo on A: back in the source, out of the target; B follows.
    editor.commands.undo()
    clock.tick()
    try await editor.save()
    _ = try await a.sync()
    _ = try await b.sync()
    XCTAssertTrue(moving.isSubset(of: Set(try NotebookStorage.readAll(at: b.library.packageURL(source.id)).pages.map { $0.id })))
    XCTAssertTrue(moving.isDisjoint(with: Set(try NotebookStorage.readAll(at: b.library.packageURL(target.id)).pages.map { $0.id })))
  }
}

extension RealServerTests {
  /// "New page > Image": the picture is the page (a one-page PDF of it, the page in the picture's proportion). Two image pages of the same photo are one
  /// asset; device B gets the page, its size and the asset's bytes, and draws the picture from it.
  func testAnImagePageTravelsToTheOtherDeviceAsOneAsset() async throws {
    let a = try device(), b = try device()
    let record = try a.library.create(title: "Image page", template: .gridDark)
    let c = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    c.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.3, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
    let png = NSMutableData()
    let d = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(d, try XCTUnwrap(c.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(d))
    let package = a.library.packageURL(record.id)
    try FileManager.default.createDirectory(at: package.appendingPathComponent("assets"), withIntermediateDirectories: true)
    let store = DirectoryAssetStore(notebook: package)
    let pdf = try ImagePagePDF.makePDF(imageData: png as Data)
    let first = try store.put(pdf), second = try store.put(try ImagePagePDF.makePDF(imageData: png as Data))
    XCTAssertEqual(first, second, "the same photo twice is one asset")
    let prepared = try PDFImporter.prepare(pdf)
    let opened = try NotebookStorage.open(at: package, makePages: { [] })
    var pages = opened.pages
    pages.append(Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: first, index: 0))))
    pages.append(Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: first, index: 0))))
    try opened.storage.write(pages: pages, strokes: [:])
    a.clock.tick()
    a.library.noteSaved(record.id, summary: NotebookSummary(pages: pages))
    let sent = try await a.sync()
    XCTAssertEqual(sent.pushed, 1)
    _ = try await b.sync()
    let read = try NotebookStorage.readAll(at: b.library.packageURL(record.id))
    XCTAssertEqual(read.pages.count, 3)
    XCTAssertEqual(read.pages[1].size, Vec2(612, 408), "the page in the picture's proportion")
    XCTAssertEqual(read.pages[2].background.pdfPage?.asset, first)
    XCTAssertEqual(try DirectoryAssetStore(notebook: b.library.packageURL(record.id)).data(for: first), pdf)
    XCTAssertEqual(PackageFiles.scan(b.library.packageURL(record.id)).filter { if case .asset = $0.kind { return true } else { return false } }.count, 1)
  }
}

/// The engine's objects over one library package, wired as the app wires them (`InkNotebookContext.open`, `ImageInsertionController`'s
/// `pasteImage`), with no screen: what a two-finger undo, a paste and a lasso move reach.
private final class HeadlessEditor {
  let document: Document
  let strokes = StrokeStore()
  let images = ImageStore()
  let content: NotebookContent
  let commands: CommandStack
  let layout: NotebookLayout
  let selection: SelectionController
  let clipboard = MemoryClipboard()
  let assets: DirectoryAssetStore
  private let saver: Autosaver
  var onSaved: (() -> Void)? { didSet { saver.onSaved = onSaved } }

  init(package: URL) throws {
    let opened = try NotebookStorage.open(at: package, makePages: { [] })
    document = Document(pages: opened.pages)
    strokes.attach(source: opened.storage)
    images.attach(source: opened.storage)
    content = NotebookContent(strokes: strokes, images: images)
    commands = CommandStack(content: content)
    let layout = NotebookLayout(document: document)
    self.layout = layout
    selection = SelectionController(content: content, commands: commands, layout: { layout }, clipboard: clipboard)
    selection.schedule = { $0() }
    assets = DirectoryAssetStore(notebook: package)
    saver = Autosaver(storage: opened.storage, document: document, store: strokes, images: images)
    selection.pasteImage = { [unowned self] data, point in
      guard let id = try? self.assets.put(data) else { return }
      self.selection.insertImage(asset: id, pixelWidth: 800, pixelHeight: 600, centredAt: point)
    }
  }

  /// What the autosave's timer (or the tab switch) does: write now; returns once the write's completion (onSaved, on the main queue) ran.
  func save() async throws {
    let before = saver.saves
    saver.flush()
    saver.waitUntilWritten()
    for _ in 0..<200 where saver.saves == before { try await Task.sleep(nanoseconds: 10_000_000) }
    XCTAssertGreaterThan(saver.saves, before, "the autosave wrote")
  }
}

private extension MemoryClipboard {
  func foregroundImage(_ data: Data) { foreignImage = data }
}
