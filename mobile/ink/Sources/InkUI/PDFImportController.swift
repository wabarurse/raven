#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers
import InkCore
import InkRender

/// Puts PDFs into the notebook as pages: from the document picker, from Files or another app's "open in" / share sheet, or, in a test run, a
/// generated one.
///
/// **Where the pages go.** After the page in the middle of the screen, as one undoable step ("pdf": one undo takes every page of the file out).
/// (There is one notebook in ravenink, so "a new notebook" is not an option; the owner can decide otherwise.) The camera glides to the first
/// new page.
///
/// **What import does**, all off the main thread: reads the file, opens it once with CoreGraphics to learn the page count and every page's size
/// (the crop box with the page's rotation: `PDFImporter`; a PDF that needs a password is refused with a message and nothing is stored), and
/// stores the file in the notebook's assets by its hash, once, however many pages and however many times it is imported. Nothing is
/// rasterised: a 200-page PDF costs 200 box lookups, and the renderer rasterises the pages in view. The main thread only inserts the pages.
final class PDFImportController: NSObject, UIDocumentPickerDelegate {
  /// What the controller needs of the screen.
  protocol Host: AnyObject {
    /// Where the imported pages go: the index after the page in the middle of the view.
    var pdfInsertionIndex: Int { get }
    func pdfPresent(_ controller: UIViewController)
    /// The pages are in the notebook (inserted at `index`): the screen shows the first.
    func pdfDidInsert(firstPageAt index: Int)
    /// Something changed that the screen shows (the readout).
    func pdfDidChange()
    func pdfShowFailure(_ message: String)
  }

  private let document: Document
  private let commands: CommandStack
  private let assets: AssetStore
  private let options: InkLaunchOptions
  private weak var host: Host?
  private let queue = DispatchQueue(label: "ink.pdf-import", qos: .userInitiated)
  /// Files imported, pages they made, failures, and what the last import cost (the HUD and the readout).
  private(set) var imported = 0
  private(set) var pagesImported = 0
  private(set) var failures = 0
  private(set) var lastImportMs = 0.0
  private(set) var lastFailure: String?

  init(document: Document, commands: CommandStack, assets: AssetStore, options: InkLaunchOptions, host: Host) {
    self.document = document
    self.commands = commands
    self.assets = assets
    self.options = options
    self.host = host
    super.init()
  }

  // MARK: Sources

  /// The toolbar's "pdf" button: the document picker, or a generated PDF when a test run says so.
  func present() {
    if let kind = options.testPDFKind {
      let data: Data
      switch kind {
      case .pages(let count): data = GeneratedPDF.sample(pageCount: count)
      case .encrypted: data = GeneratedPDF.encrypted()
      case .broken: data = Data("this is not a pdf".utf8)
      }
      importData(data)
      return
    }
    // `asCopy`: the system hands over a copy in the app's own temporary directory, so no security scope has to be kept open.
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
    picker.allowsMultipleSelection = false
    picker.delegate = self
    host?.pdfPresent(picker)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first else { return }
    open(url: url)
  }

  /// A PDF file at `url` (the picker's copy, or another app's "open in": the system copies those into the app's Inbox).
  func open(url: URL) {
    queue.async { [weak self] in
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      do {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        self?.prepareAndInsert(data)
        // "Open in" copies the file into the app's Documents/Inbox, and nothing else ever removes it: every PDF shared to the app would
        // stay there beside its copy in the notebook's assets. The import has read (and stored) it by now: the Inbox copy goes.
        Self.removeIfInbox(url)
      } catch {
        DispatchQueue.main.async { self?.fail("the file could not be read: \(error.localizedDescription)") }
      }
    }
  }

  /// Deletes `url` if it is in this app's Documents/Inbox (where the system puts a file another app handed over); never anything else.
  static func removeIfInbox(_ url: URL) {
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path + "/"
    guard url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(inbox) else { return }
    try? FileManager.default.removeItem(at: url)
  }

  /// The bytes of a PDF (a generated one, or one read from a file).
  /// `done` runs on the main queue with whether the pages are in the notebook (false: the PDF could not be read or stored, nothing changed).
  func importData(_ data: Data, done: ((Bool) -> Void)? = nil) {
    queue.async { [weak self] in
      guard let self else { DispatchQueue.main.async { done?(false) }; return }
      self.prepareAndInsert(data, done: done)
    }
  }

  // MARK: Importing

  /// On the import queue: measures the PDF, keeps it, and hands the pages to the main queue.
  private func prepareAndInsert(_ data: Data, done: ((Bool) -> Void)? = nil) {
    let started = ProcessInfo.processInfo.systemUptime
    do {
      let prepared = try PDFImporter.prepare(data)
      let asset = try assets.put(prepared.data)
      let pages = prepared.pages.enumerated().map { index, info in
        Page(size: info.size, background: .pdf(PDFPageRef(asset: asset, index: index)))
      }
      let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
      DispatchQueue.main.async { [weak self] in
        // (Inserted first, then told: `done?(insert(...))` would skip the insert when there is no `done`.)
        let inserted = self?.insert(pages, importMs: ms) ?? false
        done?(inserted)
      }
    } catch let failure as PDFFailure {
      DispatchQueue.main.async { [weak self] in self?.fail("\(failure)"); done?(false) }
    } catch {
      DispatchQueue.main.async { [weak self] in self?.fail("the PDF could not be stored: \(error)"); done?(false) }
    }
  }

  @discardableResult
  private func insert(_ pages: [Page], importMs: Double) -> Bool {
    guard let host, !pages.isEmpty else { return false }
    let index = min(max(host.pdfInsertionIndex, 0), document.pages.count)
    commands.perform(InsertPagesCommand(document: document, pages: pages, at: index))
    lastImportMs = importMs
    imported += 1
    pagesImported += pages.count
    host.pdfDidInsert(firstPageAt: index)
    host.pdfDidChange()
    return true
  }

  private func fail(_ why: String) {
    failures += 1
    lastFailure = why
    host?.pdfShowFailure(why)
    host?.pdfDidChange()
  }
}
#endif
