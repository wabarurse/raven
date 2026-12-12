#if canImport(UIKit)
import UIKit
import simd
import InkCore
import InkRender

/// Everything about the selection's menu that is not the lasso itself: when Apple's native edit menu (`SelectionEditMenu`) is up and where
/// its arrow points, what each entry does (`SelectionController.perform`; "take screenshot" is this object's: the picture of the selection
/// in the system share sheet), and the picture's render. The notebook view controller only wires it to the screen.
///
/// What is up follows the model (`SelectionMenuItem.wanted`: the selection's menu after a tap inside its area, "paste" after a hold on empty
/// paper with something on the clipboard). It comes up only when everything is still; it goes away, and stays away until the next tap, when
/// the page moves (pan, pinch, fling), the selection is lifted or a touch is on the tool.
///
/// It depends on what it needs of the screen through `Host` (the camera, whether anything is moving, the renderer's picture, a place to
/// present the share sheet), never on the view controller, so it can be driven by a test host.
final class SelectionMenuController {
  /// What the menu needs of the notebook screen.
  protocol Host: AnyObject {
    /// The view the menu is installed on and points into (its bounds keep the arrow on screen).
    var menuContainer: UIView { get }
    var menuCamera: Camera { get }
    /// Nothing is moving the page and no tool is working: the only time the menu is shown.
    var menuIsStill: Bool { get }
    /// A tool is working (a finger is moving the selection, a stroke is being drawn).
    var menuToolIsBusy: Bool { get }
    /// The view the screenshot's preview card covers (the window, so it is over the toolbar too).
    var menuOverlayHost: UIView { get }
    /// Device pixels per point of the screen the notebook is on.
    var menuScreenScale: Double { get }
    /// The GPU part of a picture of `rect` of `page` (the renderer the screen uses); `finish` it on any queue.
    func menuPicture(page: PageID, rect: Rect, pixelsPerUnit: Double) -> NotebookRenderer.PendingImage?
    func menuPresent(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?)
    /// An action changed something the screen shows (the readout, the toolbar).
    func menuDidAct()
  }

  /// A system dismissal (a tap elsewhere) is taken as the user's "away" after this long: the lasso tool reads the same tap and decides for
  /// itself (inside the area it hides the menu, outside it clears the selection), and the model must not be changed under it.
  static let dismissGrace = 0.25

  private let editMenu = SelectionEditMenu()
  private let selection: SelectionController
  /// Set by the screen once it exists (the screen creates this object while it is being built); the menu is installed on its container.
  weak var host: Host? {
    didSet { if let host { editMenu.install(on: host.menuContainer) } }
  }
  /// The size of the last picture (the readout's `shot`).
  private(set) var lastShot = "none"
  /// The camera when the paste menu came up: a page that moves from there takes it down.
  private var pasteCamera: (centre: Vec2, zoom: Double)?
  /// The screenshot flow's milliseconds (render, preview up, encode, write, sheet made, sheet presented): the readout and the numbers a review prints.
  private(set) var lastShotMs = "none"
  /// The PNG of the last screenshot was put on the pasteboard (Copy).
  private(set) var screenshotCopied = false
  private var screenshotPreview: ScreenshotPreview?
  private var screenshotJob: ScreenshotJob?
  private var screenshotSheet: UIActivityViewController?
  private var screenshotTimes: [String: Double] = [:]

  init(selection: SelectionController) {
    self.selection = selection
    editMenu.onPick = { [weak self] item in self?.perform(item) }
    selection.imageProvider = { [weak self] page, rect in self?.makePictureEncoder(page: page, rect: rect) }
  }

  var isVisible: Bool { editMenu.isUp }
  /// The screenshot's preview card is up.
  var isPreviewUp: Bool { screenshotPreview != nil }

  // MARK: Showing

  /// Brings the native menu up or takes it down to match what the model wants. The paste menu comes up under the finger that holds (the
  /// page may be "touched" by it) and goes away when the page moves from where it was, when the finger travels or when anything else is tapped.
  func update() {
    guard let host else { return }
    let state = selection.state
    let camera = host.menuCamera
    let still = host.menuIsStill && !state.isLifted && !selection.hasPendingDrop
    let wanted = SelectionMenuItem.wanted(state, clipboardHasInk: selection.hasClip)
    if let shown = editMenu.mode, shown != wanted { editMenu.dismiss() }   // the model moved on: a tap hid it, the selection changed
    if wanted != .paste { pasteCamera = nil }
    guard let wanted else { return }
    var ok = still
    if wanted == .paste {
      let moved = pasteCamera.map { simd_distance($0.centre, camera.centre) * camera.zoom > 2 || abs($0.zoom - camera.zoom) > 1e-6 } ?? false
      ok = !moved && !state.isLifted && !selection.hasPendingDrop
    }
    if editMenu.mode == wanted {
      if !ok {
        editMenu.dismiss()
        forget(wanted)
      } else if !editMenu.isUp, CACurrentMediaTime() - editMenu.dismissedAt > Self.dismissGrace {
        editMenu.dismiss()   // the system took it down (a tap on a toolbar button, ...): it does not come back by itself
        forget(wanted)
      }
      return
    }
    guard ok, let source = source(for: wanted, host: host) else { return }
    if wanted == .paste { pasteCamera = (camera.centre, camera.zoom) }
    editMenu.present(wanted, at: source)
  }

  /// The model says the menu is not wanted any more.
  private func forget(_ mode: SelectionMenuMode) {
    switch mode {
    case .selection: selection.hideMenu()
    case .paste: selection.state.offerPaste(at: nil)
    }
  }

  /// Where the menu's arrow points, in the container's points: the top centre of the selected area (the menu sits above it; the system
  /// flips it below when there is no room), or the place of the hold that offered "paste".
  private func source(for mode: SelectionMenuMode, host: Host) -> CGPoint? {
    let bounds = host.menuContainer.bounds.insetBy(dx: 8, dy: 8)
    var point: CGPoint
    switch mode {
    case .selection:
      guard let rect = selectedAreaOnGlass(host) else { return nil }
      point = CGPoint(x: rect.midX, y: rect.minY)
    case .paste:
      guard let offer = selection.state.pasteOffer else { return nil }
      let view = host.menuCamera.viewPoint(fromNotebook: offer)
      point = CGPoint(x: view.x, y: view.y)
    }
    point.x = min(max(point.x, bounds.minX), bounds.maxX)
    point.y = min(max(point.y, bounds.minY), bounds.maxY)
    return point
  }

  /// The selected area's bounds on the glass.
  private func selectedAreaOnGlass(_ host: Host) -> CGRect? {
    guard let current = selection.selection, let frame = selection.frame(of: current.page) else { return nil }
    let corners = SelectionGeometry(selection: current, pageOrigin: frame.rect.origin).viewCorners(host.menuCamera)
    guard let minX = corners.map({ $0.x }).min(), let maxX = corners.map({ $0.x }).max(), let minY = corners.map({ $0.y }).min(),
          let maxY = corners.map({ $0.y }).max() else { return nil }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  // MARK: Acting

  /// What the user picked in the menu.
  private func perform(_ item: SelectionMenuItem) {
    // Not while a drop is waiting for its commit or a touch is moving the selection (the menu is dismissed then; a late pick is stale).
    guard let host, !host.menuToolIsBusy, !selection.state.isLifted, !selection.hasPendingDrop else { return }
    if item == .screenshot { takeScreenshot() }
    selection.perform(item)
    update()
    host.menuDidAct()
  }

  /// Pastes the clipboard at the middle of the view, on the page under it (the Debug menu's, and a keyboard shortcut's, entry).
  func pasteAtViewCentre() {
    guard let host else { return }
    selection.paste(at: host.menuCamera.centre)
    update()
    host.menuDidAct()
  }

  // MARK: The picture

  /// Device pixels to a page unit for a picture of a selection: 3, as much as the iPad's 2.8 at the fit zoom, but never a side over 4096 pixels.
  static func imageScale(for box: Rect) -> Double { min(3.0, 4096 / max(box.width, box.height, 1)) }

  /// The GPU part of a picture of `rect` of `page` now; the closure it returns waits for the GPU and encodes the PNG on any queue.
  private func makePictureEncoder(page: PageID, rect: Rect) -> (() -> Data?)? {
    guard let host else { return nil }
    // The scale is chosen for the part that is drawn (the box clipped to its page): a selection grown past the page's edge would
    // otherwise get a coarser picture than its visible part needs.
    let box = screenshotBox(page: page, rect: rect)
    guard let pending = host.menuPicture(page: page, rect: box, pixelsPerUnit: Self.imageScale(for: box)) else { return nil }
    lastShot = "\(pending.width)x\(pending.height)"
    return { PNGEncoder.encode(pending.finish()) }
  }

  // MARK: The screenshot: preview, then copy or share (the flow of ravenh)

  /// `rect` of `page` padded a little and clipped to the page: the part a picture of a selected area shows.
  private func screenshotBox(page: PageID, rect: Rect) -> Rect {
    let padded = rect.insetBy(dx: -6, dy: -6)
    let size = selection.frame(of: page)?.rect.size ?? Vec2(padded.maxX, padded.maxY)
    let lo = Vec2(max(padded.minX, 0), max(padded.minY, 0)), hi = Vec2(min(padded.maxX, size.x), min(padded.maxY, size.y))
    return Rect(x: lo.x, y: lo.y, width: max(hi.x - lo.x, 0), height: max(hi.y - lo.y, 0))
  }

  /// Take Screenshot: the selected area's bounding box, paper and ruling included, drawn at the pixels the screen shows it with (capped:
  /// `ScreenshotPlan`) and put on a preview card AT ONCE; the PNG is encoded and written off the main thread meanwhile (`ScreenshotJob`).
  /// Copy puts the PNG on the pasteboard, Share opens the system share sheet from its button, Cancel only takes the card down (the selection
  /// stays). The sheet saves through the system: this app asks for no Photos permission.
  private func takeScreenshot() {
    guard screenshotPreview == nil, let host, let current = selection.selection else { return }
    let overlay = host.menuOverlayHost
    let t0 = CACurrentMediaTime()
    let box = screenshotBox(page: current.page, rect: current.area)
    let ppu = ScreenshotPlan.pixelsPerUnit(areaSize: Vec2(box.width, box.height), zoom: host.menuCamera.zoom, screenScale: host.menuScreenScale)
    guard let image = host.menuPicture(page: current.page, rect: box, pixelsPerUnit: ppu)?.finish(), let cg = PNGEncoder.cgImage(image) else { return }
    lastShot = "\(image.width)x\(image.height)"
    let t1 = CACurrentMediaTime()
    let picture = UIImage(cgImage: cg)
    let job = ScreenshotJob(image)
    let preview = ScreenshotPreview(image: picture, frame: overlay.bounds)
    preview.onCancel = { [weak self] in self?.dismissScreenshotPreview() }
    preview.onCopy = { [weak self] in
      job.whenReady { data in
        guard let data else { return }
        UIPasteboard.general.setItems([["public.png": data]], options: [:])
        UIAccessibility.post(notification: .announcement, argument: "Image copied")
        self?.screenshotCopied = true
        self?.host?.menuDidAct()
      }
      self?.dismissScreenshotPreview()
    }
    preview.onShare = { [weak self] button in self?.shareScreenshot(picture, job: job, from: button) }
    overlay.addSubview(preview)
    screenshotPreview = preview
    screenshotJob = job
    screenshotSheet = nil
    screenshotCopied = false
    screenshotTimes = ["render": (t1 - t0) * 1000, "preview": (CACurrentMediaTime() - t0) * 1000]
    refreshShotTimes()
    // The share sheet costs most of a second to make the first time: make it now, a turn after the card has painted, not at the tap.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.screenshotPreview === preview else { return }
      let made = CACurrentMediaTime()
      self.screenshotSheet = Self.makeShareSheet(picture, job: job)
      self.screenshotTimes["sheetInit"] = (CACurrentMediaTime() - made) * 1000
      self.refreshShotTimes()
    }
    job.whenReady { [weak self] _ in
      self?.screenshotTimes["encode"] = job.encodeMs
      self?.screenshotTimes["write"] = job.writeMs
      self?.refreshShotTimes()
    }
  }

  private static func makeShareSheet(_ picture: UIImage, job: ScreenshotJob) -> UIActivityViewController {
    UIActivityViewController(activityItems: [ScreenshotShareItem(job: job, placeholder: picture)], applicationActivities: nil)
  }

  /// Share: the sheet (made already, or made now) opens from the Share button; the card goes when the sheet is done.
  private func shareScreenshot(_ picture: UIImage, job: ScreenshotJob, from button: UIView) {
    let tap = CACurrentMediaTime()
    let sheet = screenshotSheet ?? Self.makeShareSheet(picture, job: job)
    screenshotSheet = nil
    sheet.popoverPresentationController?.sourceView = button
    sheet.popoverPresentationController?.sourceRect = button.bounds
    sheet.completionWithItemsHandler = { [weak self] _, _, _, _ in self?.dismissScreenshotPreview() }
    host?.menuPresent(sheet, animated: false) { [weak self] in
      self?.screenshotTimes["sheet"] = (CACurrentMediaTime() - tap) * 1000
      self?.refreshShotTimes()
    }
  }

  private func dismissScreenshotPreview() {
    screenshotPreview?.removeFromSuperview()
    screenshotPreview = nil
    screenshotJob = nil
    screenshotSheet = nil
    host?.menuDidAct()
  }

  private func refreshShotTimes() {
    let order = ["render", "preview", "encode", "write", "sheetInit", "sheet"]
    lastShotMs = order.compactMap { key in screenshotTimes[key].map { "\(key):\(Int($0.rounded()))" } }.joined(separator: ",")
    host?.menuDidAct()
  }
}
#endif
