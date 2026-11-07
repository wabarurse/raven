import Capacitor
import UIKit
import WebKit

/// The native side of the mobile app (src/lib/native.ts): SQLite, the file
/// blob store, PDF export, the share sheet, clipboard and external links —
/// the Capacitor counterpart of desktop v2's src-tauri commands.
///
/// Locations are the Expo app's, so an update in place keeps on-device data:
/// databases in Documents/SQLite/<name> (expo-sqlite), blobs under Documents/
/// (expo-file-system's Paths.document).
@objc(TwozeroNativePlugin)
public class TwozeroNativePlugin: CAPPlugin, CAPBridgedPlugin {
  public let identifier = "TwozeroNativePlugin"
  public let jsName = "TwozeroNative"
  public let pluginMethods: [CAPPluginMethod] = [
    "config", "dbAll", "dbRun", "dbBatch", "dbExec",
    "blobHas", "blobWrite", "blobRead", "blobDownload", "blobUpload", "blobRemove", "blobImport", "blobRename", "blobCopy",
    "tempWrite", "fileRemove", "exportPdf", "share", "openExternal", "copyText", "copyImage", "writeReport",
  ].map { CAPPluginMethod(name: $0, returnType: CAPPluginReturnPromise) }

  private let files = FileManager.default
  private let queue = DispatchQueue(label: "com.wabarurse.twozero2.native")
  private let cleanupQueue = DispatchQueue(label: "com.wabarurse.twozero2.cleanup", qos: .utility)
  private var databases: [String: SQLiteDatabase] = [:]
  private var printer: PdfPrinter?

  private var documents: URL { files.urls(for: .documentDirectory, in: .userDomainMask)[0] }
  private var caches: URL { files.urls(for: .cachesDirectory, in: .userDomainMask)[0] }
  private var temp: URL { caches.appendingPathComponent("twozero-tmp", isDirectory: true) }

  /// Launched with `--raven-self-test` (scripts/ios.mjs): the web app runs its native checks.
  private var selfTest: Bool { ProcessInfo.processInfo.arguments.contains("--raven-self-test") }

  /// `-RAVEN_TEST_API_URL <url>` (a launch argument; the XCUITest gesture matrix
  /// passes a closed loopback port): pins the API so no request can leave the
  /// machine, like the e2e harness's `testApiBaseUrl`. Debug builds only
  /// (`scripts/ios.mjs` builds `-configuration Debug`); a Release build keeps
  /// the server baked in at build time.
  private var testApiBaseUrl: String? {
    #if DEBUG
    let url = UserDefaults.standard.string(forKey: "RAVEN_TEST_API_URL")
    return (url?.isEmpty ?? true) ? nil : url
    #else
    return nil
    #endif
  }

  @objc func config(_ call: CAPPluginCall) {
    var result: [String: Any] = ["documents": documents.absoluteString, "cache": caches.absoluteString, "selfTest": selfTest]
    if let testApiBaseUrl { result["testApiBaseUrl"] = testApiBaseUrl }
    call.resolve(result)
  }

  // MARK: - SQLite

  private func database(_ name: String) throws -> SQLiteDatabase {
    guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { throw SQLiteError(message: "Invalid database name \(name)") }
    if let open = databases[name] { return open }
    let db = try SQLiteDatabase(url: documents.appendingPathComponent("SQLite", isDirectory: true).appendingPathComponent(name))
    databases[name] = db
    return db
  }

  /// Run work off-main, defaulting to the serial database/file queue.
  private func run(_ call: CAPPluginCall, on worker: DispatchQueue? = nil, _ body: @escaping () throws -> PluginCallResultData?) {
    (worker ?? queue).async {
      do {
        if let result = try body() { call.resolve(result) } else { call.resolve() }
      } catch {
        call.reject(error.localizedDescription)
      }
    }
  }

  private func params(_ value: Any?) -> [Any] {
    (value as? [Any] ?? []).map { $0 is NSNull ? NSNull() : $0 }
  }

  @objc func dbAll(_ call: CAPPluginCall) {
    let (name, sql, args) = (call.getString("db") ?? "", call.getString("sql") ?? "", params(call.options["params"]))
    run(call) { ["rows": try self.database(name).query(sql, args)] }
  }

  @objc func dbRun(_ call: CAPPluginCall) {
    let (name, sql, args) = (call.getString("db") ?? "", call.getString("sql") ?? "", params(call.options["params"]))
    run(call) { try self.database(name).query(sql, args); return nil }
  }

  @objc func dbBatch(_ call: CAPPluginCall) {
    let name = call.getString("db") ?? ""
    let ops = (call.options["ops"] as? [[String: Any]] ?? []).map { (sql: $0["sql"] as? String ?? "", params: params($0["params"])) }
    run(call) { try self.database(name).batch(ops); return nil }
  }

  @objc func dbExec(_ call: CAPPluginCall) {
    let (name, sql) = (call.getString("db") ?? "", call.getString("sql") ?? "")
    run(call) { try self.database(name).exec(sql); return nil }
  }

  // MARK: - Blob store (Documents/<rel>)

  struct BlobError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  /// A store-relative path → file URL, refusing anything that escapes Documents/.
  private func blob(_ rel: String?) throws -> URL {
    guard let rel, !rel.isEmpty, !rel.hasPrefix("/"), !rel.split(separator: "/").contains("..") else {
      throw BlobError(message: "Invalid blob path \(rel ?? "")")
    }
    return documents.appendingPathComponent(rel)
  }

  private func prepare(_ destination: URL) throws {
    try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
  }

  @objc func blobHas(_ call: CAPPluginCall) {
    run(call) { ["exists": self.files.fileExists(atPath: try self.blob(call.getString("rel")).path)] }
  }

  @objc func blobWrite(_ call: CAPPluginCall) {
    run(call) {
      let url = try self.blob(call.getString("rel"))
      guard let data = Data(base64Encoded: call.getString("base64") ?? "") else { throw BlobError(message: "Invalid base64") }
      try self.prepare(url)
      try data.write(to: url, options: .atomic)
      return nil
    }
  }

  @objc func blobRead(_ call: CAPPluginCall) {
    run(call) {
      let url = try self.blob(call.getString("rel"))
      guard self.files.fileExists(atPath: url.path) else { return ["base64": NSNull()] }
      return ["base64": try Data(contentsOf: url).base64EncodedString()]
    }
  }

  /// Extra request headers from the web side — the api token (`Authorization: Bearer …`)
  /// for our own API. The web side decides per URL; this side sends them verbatim.
  private func applyHeaders(_ call: CAPPluginCall, to request: inout URLRequest) {
    for (name, value) in call.getObject("headers") ?? [:] {
      if let value = value as? String { request.setValue(value, forHTTPHeaderField: name) }
    }
  }

  @objc func blobDownload(_ call: CAPPluginCall) {
    let destination: URL
    do { destination = try blob(call.getString("rel")) } catch { call.reject(error.localizedDescription); return }
    guard let url = URL(string: call.getString("url") ?? "") else { call.reject("Invalid URL"); return }
    var request = URLRequest(url: url)
    applyHeaders(call, to: &request)
    URLSession.shared.downloadTask(with: request) { location, response, error in
      if let error { call.reject("blob download failed: \(error.localizedDescription)"); return }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard let location, (200..<300).contains(status) else { call.reject("blob download failed (\(status)): \(url.absoluteString)"); return }
      do {
        try self.prepare(destination)
        try self.files.moveItem(at: location, to: destination)
        call.resolve()
      } catch {
        call.reject(error.localizedDescription)
      }
    }.resume()
  }

  /// PUT the stored bytes; a missing file is skipped (the row outlived its blob — nothing to upload).
  @objc func blobUpload(_ call: CAPPluginCall) {
    let source: URL
    do { source = try blob(call.getString("rel")) } catch { call.reject(error.localizedDescription); return }
    guard files.fileExists(atPath: source.path) else { call.resolve(); return }
    guard let url = URL(string: call.getString("url") ?? "") else { call.reject("Invalid URL"); return }
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    let contentType = call.getString("contentType") ?? ""
    request.setValue(contentType.isEmpty ? "application/octet-stream" : contentType, forHTTPHeaderField: "Content-Type")
    applyHeaders(call, to: &request)
    URLSession.shared.uploadTask(with: request, fromFile: source) { _, response, error in
      if let error { call.reject("blob upload failed: \(error.localizedDescription)"); return }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200..<300).contains(status) else { call.reject("blob upload failed (\(status)): \(url.absoluteString)"); return }
      call.resolve()
    }.resume()
  }

  @objc func blobRemove(_ call: CAPPluginCall) {
    run(call) {
      let url = try self.blob(call.getString("rel"))
      if self.files.fileExists(atPath: url.path) { try self.files.removeItem(at: url) }
      return nil
    }
  }

  /// Move (or copy) an absolute file URL/path — a temp export, a picked file — into the store.
  @objc func blobImport(_ call: CAPPluginCall) {
    run(call) {
      let destination = try self.blob(call.getString("rel"))
      let source = BlobLoader.fileURL(fromPathOrUri: call.getString("from") ?? "")
      try self.prepare(destination)
      if call.getBool("copy") ?? false { try self.files.copyItem(at: source, to: destination) } else { try self.files.moveItem(at: source, to: destination) }
      return nil
    }
  }

  @objc func blobRename(_ call: CAPPluginCall) {
    run(call) {
      let source = try self.blob(call.getString("from")), destination = try self.blob(call.getString("to"))
      guard self.files.fileExists(atPath: source.path) else { return nil }
      try self.prepare(destination)
      try self.files.moveItem(at: source, to: destination)
      return nil
    }
  }

  @objc func blobCopy(_ call: CAPPluginCall) {
    run(call) {
      let source = try self.blob(call.getString("from")), destination = try self.blob(call.getString("to"))
      guard self.files.fileExists(atPath: source.path) else { return ["copied": false] }
      try self.prepare(destination)
      try self.files.copyItem(at: source, to: destination)
      return ["copied": true]
    }
  }

  // MARK: - Temp files

  @objc func tempWrite(_ call: CAPPluginCall) {
    run(call) {
      let name = (call.getString("name") ?? "file").replacingOccurrences(of: "/", with: "_")
      guard let data = Data(base64Encoded: call.getString("base64") ?? "") else { throw BlobError(message: "Invalid base64") }
      let url = self.temp.appendingPathComponent(name)
      try self.prepare(url)
      try data.write(to: url, options: .atomic)
      return ["url": url.absoluteString]
    }
  }

  /// Delete a scratch file/dir — only inside the caches or temp directories.
  @objc func fileRemove(_ call: CAPPluginCall) {
    // Cache deletion must not hold up SQLite reads or the editor's next action.
    run(call, on: cleanupQueue) {
      let url = BlobLoader.fileURL(fromPathOrUri: call.getString("url") ?? "").standardizedFileURL
      let allowed = [self.caches, FileManager.default.temporaryDirectory].map { $0.standardizedFileURL.path }
      guard allowed.contains(where: { url.path.hasPrefix($0 + "/") }) else { throw BlobError(message: "Refusing to delete \(url.path)") }
      if self.files.fileExists(atPath: url.path) { try self.files.removeItem(at: url) }
      return nil
    }
  }

  // MARK: - PDF export + sharing

  /// Print-ready HTML → paginated A4 PDF (the note's own @page margins), then the share sheet.
  @objc func exportPdf(_ call: CAPPluginCall) {
    let html = call.getString("html") ?? ""
    let name = (call.getString("fileName") ?? "note.pdf").replacingOccurrences(of: "/", with: "_")
    let share = call.getBool("share") ?? true
    DispatchQueue.main.async {
      let exportDirectory = self.temp.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
      let destination = (share ? exportDirectory : self.temp).appendingPathComponent(name)
      let printer = PdfPrinter()
      self.printer = printer
      printer.render(html: html) { data in
        self.printer = nil
        guard let data else { call.resolve(["ok": false, "error": "Could not render the PDF"]); return }
        do {
          try self.prepare(destination)
          try data.write(to: destination, options: .atomic)
        } catch {
          if share { self.cleanupQueue.async { try? self.files.removeItem(at: exportDirectory) } }
          call.resolve(["ok": false, "error": error.localizedDescription])
          return
        }
        if !share { call.resolve(["ok": true, "url": destination.absoluteString]); return }
        self.presentShare(destination, cleanup: exportDirectory) { completed in
          call.resolve(completed ? ["ok": true] : ["ok": false, "canceled": true])
        }
      }
    }
  }

  /// The share sheet for a file URL/path, or for bytes written under `name`.
  @objc func share(_ call: CAPPluginCall) {
    var cleanup: URL?
    let url: URL
    if let base64 = call.getString("base64") {
      guard let data = Data(base64Encoded: base64) else { call.reject("Invalid base64"); return }
      // A per-share folder keeps the attachment's own name for the receiving app.
      let name = (call.getString("name") ?? "Attachment").replacingOccurrences(of: "/", with: "_")
      let folder = temp.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
      url = folder.appendingPathComponent(name.isEmpty ? "Attachment" : name)
      do {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
      } catch {
        call.reject(error.localizedDescription)
        return
      }
      cleanup = folder
    } else {
      url = BlobLoader.fileURL(fromPathOrUri: call.getString("url") ?? "")
    }
    DispatchQueue.main.async {
      self.presentShare(url, cleanup: cleanup) { completed in
        call.resolve(completed ? ["ok": true] : ["ok": false, "canceled": true])
      }
    }
  }

  private func finishShare(_ completed: Bool, cleanup: URL?, completion: (Bool) -> Void) {
    if let cleanup { cleanupQueue.async { try? self.files.removeItem(at: cleanup) } }
    // UIKit calls this on dismissal. Never keep the main thread or the caller
    // waiting for file coordination/deletion after cancelling or sharing.
    completion(completed)
  }

  private func presentShare(_ url: URL, cleanup: URL? = nil, completion: @escaping (Bool) -> Void) {
    guard let presenter = bridge?.viewController else { finishShare(false, cleanup: cleanup, completion: completion); return }
    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    sheet.completionWithItemsHandler = { _, completed, _, _ in
      self.finishShare(completed, cleanup: cleanup, completion: completion)
    }
    // iPad presents it as a popover anchored to the middle of the screen.
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = presenter.view
      popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
      popover.permittedArrowDirections = []
    }
    presenter.present(sheet, animated: true)
  }

  #if DEBUG
  @MainActor static func shareCleanupSelfTest() async throws -> [String] {
    let plugin = TwozeroNativePlugin()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("share-cleanup-\(UUID().uuidString)")
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    for folder in [first, second] {
      let pdf = folder.appendingPathComponent("Notebook.pdf")
      try plugin.prepare(pdf)
      try Data("export fixture".utf8).write(to: pdf)
    }
    // Hold the disk worker to model slow file-provider cleanup. The main actor
    // must receive cancellation before that worker is released.
    let gate = DispatchSemaphore(value: 0)
    var released = false
    plugin.cleanupQueue.async { gate.wait() }
    defer {
      if !released { gate.signal() }
      try? FileManager.default.removeItem(at: root)
    }
    var result: Bool?
    plugin.finishShare(false, cleanup: first) { result = $0 }
    guard result == false && plugin.files.fileExists(atPath: first.path) else {
      throw BlobError(message: "Share cancellation waited for cleanup")
    }
    gate.signal()
    released = true
    await withCheckedContinuation { done in plugin.cleanupQueue.async { done.resume() } }
    guard !plugin.files.fileExists(atPath: first.path), plugin.files.fileExists(atPath: second.path) else {
      throw BlobError(message: "Old share cleanup removed a newer export")
    }
    plugin.finishShare(true, cleanup: second) { result = $0 }
    guard result == true else { throw BlobError(message: "Successful share did not finish") }
    await withCheckedContinuation { done in plugin.cleanupQueue.async { done.resume() } }
    guard !plugin.files.fileExists(atPath: second.path) else { throw BlobError(message: "Share scratch files were not removed") }
    return ["share cancellation returns before slow cleanup", "old share cleanup preserves newer exports", "successful share also cleans up in the background"]
  }
  #endif

  // MARK: - Links + clipboard

  @objc func openExternal(_ call: CAPPluginCall) {
    guard let url = URL(string: call.getString("url") ?? ""), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else {
      call.reject("Only web and mail links open externally")
      return
    }
    DispatchQueue.main.async {
      UIApplication.shared.open(url) { opened in opened ? call.resolve() : call.reject("Could not open \(url.absoluteString)") }
    }
  }

  @objc func copyText(_ call: CAPPluginCall) {
    DispatchQueue.main.async {
      UIPasteboard.general.string = call.getString("text") ?? ""
      call.resolve()
    }
  }

  @objc func copyImage(_ call: CAPPluginCall) {
    guard let data = Data(base64Encoded: call.getString("base64") ?? ""), let image = UIImage(data: data) else { call.reject("Could not read the image"); return }
    DispatchQueue.main.async {
      UIPasteboard.general.image = image
      call.resolve()
    }
  }

  // MARK: - Self-test report

  @objc func writeReport(_ call: CAPPluginCall) {
    run(call) {
      try (call.getString("json") ?? "{}").write(to: self.documents.appendingPathComponent("self-test.json"), atomically: true, encoding: .utf8)
      return nil
    }
  }
}

/// Renders HTML in an offscreen WKWebView and prints it to paginated A4 PDF
/// data with UIPrintPageRenderer (UIKit's print path, as expo-print used).
/// Margins are exportNotePdf's `@page { margin: 24mm 18mm }`, which the print
/// formatter itself ignores.
final class PdfPrinter: NSObject, WKNavigationDelegate {
  private var webView: WKWebView?
  private var completion: ((Data?) -> Void)?

  func render(html: String, completion: @escaping (Data?) -> Void) {
    self.completion = completion
    let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 595.2, height: 841.8))
    webView.navigationDelegate = self
    self.webView = webView
    webView.loadHTMLString(html, baseURL: nil)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    // Let images and math finish laying out before printing.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.print(webView) }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(nil) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(nil) }

  private func print(_ webView: WKWebView) {
    let mm: CGFloat = 72 / 25.4
    let paper = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
    let renderer = UIPrintPageRenderer()
    renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
    renderer.setValue(NSValue(cgRect: paper), forKey: "paperRect")
    renderer.setValue(NSValue(cgRect: paper.insetBy(dx: 18 * mm, dy: 24 * mm)), forKey: "printableRect")
    let data = NSMutableData()
    UIGraphicsBeginPDFContextToData(data, paper, nil)
    renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
    for page in 0..<renderer.numberOfPages {
      UIGraphicsBeginPDFPage()
      renderer.drawPage(at: page, in: UIGraphicsGetPDFContextBounds())
    }
    UIGraphicsEndPDFContext()
    finish(renderer.numberOfPages > 0 ? data as Data : nil)
  }

  private func finish(_ data: Data?) {
    webView?.navigationDelegate = nil
    webView = nil
    completion?(data)
    completion = nil
  }
}
