import Capacitor
import PDFKit
import UIKit

/// The PencilKit handwriting surface for the Svelte notebook screen
/// (src/screens/HnoteScreen.svelte). Capacitor can't put a native view inside
/// the DOM, so the screen measures a placeholder element and this plugin lays
/// one `TwozeroHnoteGroundView` over the webview at that rect, keeps it in
/// sync (`update`), hides it while web sheets cover it, and forwards the
/// view's events as plugin events. Also the module-level PDF helpers the Expo
/// module had (rasterizePdf, exportPagesToPdf).
@objc(HnoteCanvasPlugin)
public class HnoteCanvasPlugin: CAPPlugin, CAPBridgedPlugin {
  public let identifier = "HnoteCanvasPlugin"
  public let jsName = "HnoteCanvas"
  public let pluginMethods: [CAPPluginMethod] = [
    CAPPluginMethod(name: "testCore", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "mount", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "update", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "unmount", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "exportDrawingToFile", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "exportPreviewToFile", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "undo", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "redo", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "scrollToPage", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "rasterizePdf", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "exportPagesToPdf", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "contentSize", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "drawStroke", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "canvasRect", returnType: CAPPluginReturnPromise),
    CAPPluginMethod(name: "panBy", returnType: CAPPluginReturnPromise),
  ]

  private var ground: TwozeroHnoteGroundView?
  /// The placeholder's rect in CSS px (= points), relative to the webview's viewport.
  private var rect = CGRect.zero

  /// `-RAVENH_UI_TEST 1` (the XCUITest gesture matrix, `ios/App/ravenUITests`):
  /// a native strip over the top of the canvas with the "test ink" and "hold
  /// stroke" hooks and the `gesture-readout` label — the same hooks ravenh's
  /// notebook screen shows under the flag, since XCUITest cannot see inside
  /// PencilKit and the web toolbar cannot reach the native view's state.
  /// Debug builds only (`scripts/ios.mjs` builds `-configuration Debug` for
  /// the self-test and the matrix); a Release build has no strip to switch on.
  #if DEBUG
  static var isUITest: Bool { UserDefaults.standard.bool(forKey: "RAVENH_UI_TEST") }
  private var uiTestBar: UIStackView?
  private var uiTestReadout: UILabel?
  private var uiTestTimer: Timer?
  #else
  static var isUITest: Bool { false }
  #endif

  @objc func testCore(_ call: CAPPluginCall) {
    #if DEBUG
    guard ProcessInfo.processInfo.arguments.contains("--raven-self-test") else { call.reject("Self-test only"); return }
    Task { @MainActor in
      guard let host = self.bridge?.webView?.superview else { call.reject("No host"); return }
      do {
        let ink = try HnotePageView.coreSelfTest(in: host)
        let motion = try await TwozeroHnoteGroundView.motionSelfTest(in: host)
        let zoomOutPan = try await TwozeroHnoteGroundView.zoomOutPanSelfTest(in: host)
        let pencilGuard = try await TwozeroHnoteGroundView.pencilGuardSelfTest(in: host)
        let sharing = try await TwozeroNativePlugin.shareCleanupSelfTest()
        call.resolve(["checks": ink + motion + zoomOutPan + pencilGuard + sharing])
      } catch { call.reject(error.localizedDescription) }
    }
    #else
    call.reject("Self-test only")
    #endif
  }

  // MARK: - Lifecycle

  @objc func mount(_ call: CAPPluginCall) {
    DispatchQueue.main.async {
      self.ground?.removeFromSuperview()
      guard let webView = self.bridge?.webView, let container = webView.superview else {
        call.reject("The webview is not in a view hierarchy yet")
        return
      }
      let view = TwozeroHnoteGroundView()
      // Named for XCUITest (the web placeholder's `data-testid` does not reach it).
      view.accessibilityIdentifier = "hnote-canvas"
      self.wire(view)
      container.addSubview(view)
      self.ground = view
      self.apply(call, to: view)
      #if DEBUG
      if Self.isUITest { self.installUITestBar(in: container) }
      #endif
      call.resolve()
    }
  }

  #if DEBUG
  private func installUITestBar(in container: UIView) {
    uiTestBar?.removeFromSuperview()
    uiTestTimer?.invalidate()
    func button(_ title: String, _ identifier: String, _ action: Selector) -> UIButton {
      let b = UIButton(type: .system)
      b.setTitle(title, for: .normal)
      b.titleLabel?.font = .systemFont(ofSize: 12)
      b.accessibilityIdentifier = identifier
      b.addTarget(self, action: action, for: .touchUpInside)
      b.setContentHuggingPriority(.required, for: .horizontal)
      return b
    }
    let readout = UILabel()
    readout.font = .systemFont(ofSize: 9)
    readout.textColor = .darkGray
    readout.lineBreakMode = .byTruncatingTail
    readout.accessibilityIdentifier = "gesture-readout"
    let bar = UIStackView(arrangedSubviews: [
      button("test ink", "test-ink-button", #selector(uiTestInk)),
      button("hold stroke", "test-hold-stroke-button", #selector(uiTestHoldStroke)),
      button("hold pencil", "test-hold-pencil-button", #selector(uiTestHoldPencil)),
      readout,
    ])
    bar.axis = .horizontal
    bar.spacing = 8
    bar.alignment = .center
    bar.backgroundColor = UIColor.white.withAlphaComponent(0.9)
    bar.isLayoutMarginsRelativeArrangement = true
    bar.layoutMargins = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
    container.addSubview(bar)
    uiTestBar = bar
    uiTestReadout = readout
    // `.common` modes: keeps refreshing while a drag or deceleration is tracking
    // (a default-mode timer pauses then and the matrix would read stale values).
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.uiTestReadout?.text = self.ground?.gestureReadout()
      self.uiTestReadout?.accessibilityLabel = self.uiTestReadout?.text
    }
    RunLoop.main.add(timer, forMode: .common)
    uiTestTimer = timer
    if let view = ground { layout(view) }
  }

  @objc private func uiTestInk() {
    ground?.drawTestStroke(promise: Promise(resolve: { _ in }, reject: { _, _ in }))
  }

  @objc private func uiTestHoldStroke() {
    ground?.holdTestStroke(seconds: 4)
  }

  @objc private func uiTestHoldPencil() {
    ground?.holdTestPencilContact(seconds: 8)
  }

  private func removeUITestBar() {
    uiTestBar?.removeFromSuperview()
    uiTestBar = nil
    uiTestTimer?.invalidate()
    uiTestTimer = nil
  }

  /// The strip follows the canvas's frame and visibility.
  private func layoutUITestBar(over view: UIView) {
    guard let bar = uiTestBar else { return }
    bar.frame = CGRect(x: view.frame.minX, y: view.frame.minY, width: view.frame.width, height: 32)
    bar.isHidden = view.isHidden
    view.superview?.bringSubviewToFront(bar)
  }
  #else
  private func removeUITestBar() {}
  private func layoutUITestBar(over view: UIView) {}
  #endif

  @objc func update(_ call: CAPPluginCall) {
    DispatchQueue.main.async {
      guard let view = self.ground else { call.resolve(); return }
      self.apply(call, to: view)
      call.resolve()
    }
  }

  @objc func unmount(_ call: CAPPluginCall) {
    DispatchQueue.main.async {
      self.ground?.removeFromSuperview()
      self.ground = nil
      self.removeUITestBar()
      call.resolve()
    }
  }

  /// Props → view, in the order the Expo view applied them (geometry before pages).
  private func apply(_ call: CAPPluginCall, to view: TwozeroHnoteGroundView) {
    if let r = call.getObject("rect") {
      rect = CGRect(x: number(r["x"]), y: number(r["y"]), width: number(r["width"]), height: number(r["height"]))
    }
    if let value = call.getDouble("minZoom") { view.minZoom = CGFloat(value) }
    if let value = call.getDouble("maxZoom") { view.maxZoom = CGFloat(value) }
    if let value = call.getDouble("pageAspectRatio") { view.pageAspectRatio = CGFloat(value) }
    if let value = call.getDouble("pageMargin") { view.pageMargin = CGFloat(value) }
    if let value = call.getDouble("pageGap") { view.pageGap = CGFloat(value) }
    if let value = call.getString("layout") { view.layout = value }
    if let tool = call.getString("tool") { view.setTool(tool) }
    if let color = call.getString("color") { view.setColor(color) }
    if let width = call.getDouble("strokeWidth") { view.setStrokeWidth(width) }
    if let hidden = call.getBool("hidden") { view.isHidden = hidden }
    layout(view)
    if let pages = call.getArray("pages") as? [[String: Any]] {
      view.setPages(pages.map(HnotePageRecord.init(json:)))
    }
  }

  private func layout(_ view: TwozeroHnoteGroundView) {
    guard let webView = bridge?.webView else { return }
    // The page never scrolls, but iOS may shift the webview's scroll view (keyboard).
    let offset = webView.scrollView.contentOffset
    view.frame = CGRect(
      x: webView.frame.minX + rect.minX - offset.x,
      y: webView.frame.minY + rect.minY - offset.y,
      width: rect.width,
      height: rect.height
    )
    layoutUITestBar(over: view)
  }

  private func number(_ value: Any?) -> CGFloat {
    CGFloat((value as? NSNumber)?.doubleValue ?? 0)
  }

  private func wire(_ view: TwozeroHnoteGroundView) {
    let forward: [(EventDispatcher, String)] = [
      (view.onDrawingChanged, "drawingChanged"),
      (view.onImagesRestored, "imagesRestored"),
      (view.onHistoryChanged, "historyChanged"),
      (view.onActivePageChange, "activePageChange"),
      (view.onRequestCreatePage, "requestCreatePage"),
      (view.onRequestPenTool, "requestPenTool"),
      (view.onPageLongPress, "pageLongPress"),
      (view.onImageTransformChanged, "imageTransformChanged"),
      (view.onSelectionScreenshot, "selectionScreenshot"),
      (view.onImageDeleteRequested, "imageDeleteRequested"),
      (view.onPasteImage, "pasteImage"),
      // Palm rejection for the web half (penPriority.ts): Pencil down / up on the canvas.
      (view.onPencilContact, "pencilContact"),
      // The load gate: HnoteScreen keeps the view `hidden` (mounted that way)
      // and its "loading…" placeholder up until this says the current page is ready.
      (view.onReadyChanged, "readyChanged"),
    ]
    for (dispatcher, event) in forward {
      dispatcher.handler = { [weak self] payload in self?.notifyListeners(event, data: payload) }
    }
  }

  // MARK: - Page-keyed functions

  private func promise(_ call: CAPPluginCall) -> Promise {
    Promise(
      resolve: { value in
        if let url = value as? String { call.resolve(["url": url]) } else { call.resolve() }
      },
      reject: { code, message in call.reject(message, code) }
    )
  }

  private func withGround(_ call: CAPPluginCall, _ body: @escaping (TwozeroHnoteGroundView) -> Void) {
    DispatchQueue.main.async {
      guard let view = self.ground else { call.reject("The handwriting canvas is not mounted", "ERR_NOT_MOUNTED"); return }
      body(view)
    }
  }

  @objc func exportDrawingToFile(_ call: CAPPluginCall) {
    guard let pageId = call.getString("pageId"), let path = call.getString("path") else { call.reject("pageId and path are required"); return }
    withGround(call) { $0.exportDrawingToFile(pageId: pageId, path: path, promise: self.promise(call)) }
  }

  @objc func exportPreviewToFile(_ call: CAPPluginCall) {
    guard let pageId = call.getString("pageId"), let path = call.getString("path") else { call.reject("pageId and path are required"); return }
    let scale = call.getDouble("scale") ?? 2
    withGround(call) { $0.exportPreviewToFile(pageId: pageId, scale: scale, path: path, promise: self.promise(call)) }
  }

  @objc func undo(_ call: CAPPluginCall) {
    guard let pageId = call.getString("pageId") else { call.reject("pageId is required"); return }
    withGround(call) { $0.undo(pageId: pageId, promise: self.promise(call)) }
  }

  @objc func redo(_ call: CAPPluginCall) {
    guard let pageId = call.getString("pageId") else { call.reject("pageId is required"); return }
    withGround(call) { $0.redo(pageId: pageId, promise: self.promise(call)) }
  }

  /// The document's laid-out size (points × live zoom) — the self-test checks
  /// an infinite canvas at least fills the viewport through this.
  @objc func contentSize(_ call: CAPPluginCall) {
    withGround(call) { view in
      let size = view.currentContentSize()
      call.resolve(["width": Double(size.width), "height": Double(size.height)])
    }
  }

  /// The natural canvas area reachable so far (x/y/width/height; negative x/y
  /// once the user has panned left/up) — the self-test watches an infinite
  /// canvas extend in all four directions through this.
  @objc func canvasRect(_ call: CAPPluginCall) {
    withGround(call) { view in
      let rect = view.currentCanvasRect()
      call.resolve(["x": Double(rect.minX), "y": Double(rect.minY), "width": Double(rect.width), "height": Double(rect.height)])
    }
  }

  /// Pans the viewport by screen points as if the user had dragged (self-test).
  @objc func panBy(_ call: CAPPluginCall) {
    let dx = CGFloat(call.getDouble("dx") ?? 0), dy = CGFloat(call.getDouble("dy") ?? 0)
    withGround(call) { $0.panBy(dx: dx, dy: dy, promise: self.promise(call)) }
  }

  /// Appends a pen stroke through natural page points, as if drawn (self-test).
  @objc func drawStroke(_ call: CAPPluginCall) {
    guard let pageId = call.getString("pageId"), let raw = call.getArray("points") as? [[String: Any]] else {
      call.reject("pageId and points are required")
      return
    }
    let points = raw.map { CGPoint(x: number($0["x"]), y: number($0["y"])) }
    withGround(call) { $0.drawStroke(pageId: pageId, points: points, promise: self.promise(call)) }
  }

  @objc func scrollToPage(_ call: CAPPluginCall) {
    let index = call.getInt("index") ?? 0
    let animated = call.getBool("animated") ?? true
    withGround(call) { $0.scrollToPage(index: index, animated: animated, promise: self.promise(call)) }
  }

  // MARK: - PDF helpers

  /// On-device PDF → per-page PNG rasterization (local-first import: no
  /// server round trip). Writes page-0001.png … page-NNNN.png into outputDir.
  @objc func rasterizePdf(_ call: CAPPluginCall) {
    guard let pdfPath = call.getString("path"), let outputDir = call.getString("outputDir") else { call.reject("path and outputDir are required"); return }
    let dpi = call.getDouble("dpi") ?? 150
    DispatchQueue.global(qos: .userInitiated).async {
      let pdfUrl = BlobLoader.fileURL(fromPathOrUri: pdfPath)
      guard let document = PDFDocument(url: pdfUrl) else {
        call.reject("Could not open PDF at \(pdfUrl.path)", "ERR_PDF_OPEN")
        return
      }
      let outUrl = BlobLoader.fileURL(fromPathOrUri: outputDir)
      do {
        try FileManager.default.createDirectory(at: outUrl, withIntermediateDirectories: true)
      } catch {
        call.reject(error.localizedDescription, "ERR_MKDIR")
        return
      }
      var pagePaths: [String] = []
      for index in 0..<document.pageCount {
        guard let page = document.page(at: index) else { continue }
        let mediaBox = page.bounds(for: .mediaBox)
        let scale = dpi / 72.0
        let size = CGSize(width: mediaBox.width * scale, height: mediaBox.height * scale)
        let image = page.thumbnail(of: size, for: .mediaBox)
        guard let png = image.pngData() else {
          call.reject("Failed to encode page \(index + 1)", "ERR_PNG")
          return
        }
        let fileUrl = outUrl.appendingPathComponent(String(format: "page-%04d.png", index + 1))
        do {
          try png.write(to: fileUrl, options: .atomic)
        } catch {
          call.reject(error.localizedDescription, "ERR_WRITE")
          return
        }
        pagePaths.append(fileUrl.absoluteString)
      }
      call.resolve(["pageCount": document.pageCount, "pagePaths": pagePaths])
    }
  }

  /// Compose pages into a single US-Letter PDF at outputPath. Each page draws
  /// its preview composite (or background, or stays blank) aspect-fit. A page
  /// flagged `tile` (an infinite note's one tall canvas) is instead scaled to
  /// the Letter width and cut into Letter-height strips, one PDF page each, so
  /// the export stays legible however long the canvas has grown.
  @objc func exportPagesToPdf(_ call: CAPPluginCall) {
    guard let outputPath = call.getString("outputPath") else { call.reject("outputPath is required"); return }
    let pages = (call.getArray("pages") as? [[String: Any]] ?? []).map {
      (preview: $0["previewPath"] as? String ?? "", background: $0["backgroundPath"] as? String ?? "", tile: $0["tile"] as? Bool ?? false)
    }
    DispatchQueue.global(qos: .userInitiated).async {
      let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
      let outUrl = BlobLoader.fileURL(fromPathOrUri: outputPath)
      let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
      do {
        try FileManager.default.createDirectory(at: outUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
        try renderer.writePDF(to: outUrl) { context in
          for page in pages {
            let source = page.preview.isEmpty ? page.background : page.preview
            guard !source.isEmpty,
              let data = try? Data(contentsOf: BlobLoader.fileURL(fromPathOrUri: source)),
              let image = UIImage(data: data), image.size.width > 0, image.size.height > 0
            else { context.beginPage(); continue } // blank page
            if page.tile {
              // The preview is the canvas's content bounding box. Fit its
              // narrower side to the page (a tall canvas fits the width and cuts
              // into Letter-height rows, a wide one fits the height and cuts into
              // Letter-width columns) and give every tile of the resulting grid
              // its own page, row-major. Each tile draws the whole image shifted
              // so its slice lands on the page; the media box clips the rest.
              let tall = image.size.height / image.size.width >= pageBounds.height / pageBounds.width
              let scale = tall ? pageBounds.width / image.size.width : pageBounds.height / image.size.height
              let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
              let columns = max(1, Int(ceil(drawSize.width / pageBounds.width - 0.001)))
              let rows = max(1, Int(ceil(drawSize.height / pageBounds.height - 0.001)))
              for row in 0..<rows {
                for column in 0..<columns {
                  context.beginPage()
                  image.draw(in: CGRect(
                    x: -CGFloat(column) * pageBounds.width, y: -CGFloat(row) * pageBounds.height,
                    width: drawSize.width, height: drawSize.height
                  ))
                }
              }
              continue
            }
            context.beginPage()
            let scale = min(pageBounds.width / image.size.width, pageBounds.height / image.size.height)
            let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(
              x: (pageBounds.width - drawSize.width) / 2,
              y: (pageBounds.height - drawSize.height) / 2,
              width: drawSize.width,
              height: drawSize.height
            ))
          }
        }
        call.resolve(["url": outUrl.absoluteString])
      } catch {
        call.reject(error.localizedDescription, "ERR_PDF_EXPORT")
      }
    }
  }
}
