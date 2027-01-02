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
    /// Device pixels per point of the screen the notebook is on.
    var menuScreenScale: Double { get }
    /// The GPU part of a picture of `rect` of `page` (the renderer the screen uses); `finish` it on any queue.
    func menuPicture(page: PageID, rect: Rect, pixelsPerUnit: Double) -> NotebookRenderer.PendingImage?
    func menuPresent(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?)
    /// The original bytes of a picture of the notebook (the file it was imported as), for sharing it.
    func menuPictureData(for asset: AssetID) -> Data?
    /// An action changed something the screen shows (the readout, the toolbar).
    func menuDidAct()
    /// "Ask" was picked: the selected area is asked about.
    func menuAsk()
    /// False while an answer is coming in: one question at a time.
    var menuCanAsk: Bool { get }
  }

  /// A system dismissal (a tap elsewhere) is taken as the user's "away" after this long: the lasso tool reads the same tap and decides for
  /// itself (inside the area it hides the menu, outside it clears the selection), and the model must not be changed under it.
  static let dismissGrace = 0.25

  private let editMenu = SelectionEditMenu()
  private let selection: SelectionController
  /// Set by the screen once it exists (the screen creates this object while it is being built); the menu is installed on its container.
  weak var host: Host? {
    didSet {
      guard let host else { return }
      // The menu is placed by the selected area, which it never covers (it flips to the side that has room).
      editMenu.targetRect = { [weak self] mode in
        guard let self, mode == .selection, let host = self.host, let area = self.selectedAreaOnGlass(host) else { return nil }
        return area.intersection(host.menuContainer.bounds)
      }
      editMenu.itemsFor = { [weak self] mode in
        SelectionMenuItem.items(for: mode, singlePicture: self?.selection.singlePicture != nil, asking: true)
      }
      editMenu.isEnabled = { [weak self] item in item != .ask || self?.host?.menuCanAsk != false }
      editMenu.install(on: host.menuContainer)
    }
  }
  /// The size of the last picture (the readout's `shot`).
  private(set) var lastShot = "none"
  /// The camera when the paste menu came up: a page that moves from there takes it down.
  private var pasteCamera: (centre: Vec2, zoom: Double)?
  /// The screenshot flow's milliseconds (render, preview up, encode, write, sheet made, sheet presented): the readout and the numbers a review prints.
  private(set) var lastShotMs = "none"
  /// The screenshot sheet while it is up.
  private var screenshotSheet: ScreenshotViewController?
  private var screenshotTimes: [String: Double] = [:]

  init(selection: SelectionController) {
    self.selection = selection
    editMenu.onPick = { [weak self] item in self?.perform(item) }
    selection.imageProvider = { [weak self] page, rect in self?.makePictureEncoder(page: page, rect: rect) }
  }

  var isVisible: Bool { editMenu.isUp }
  /// The screenshot sheet is up.
  var isPreviewUp: Bool { screenshotSheet != nil }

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
    if item == .share { sharePicture() }
    if item == .ask { host.menuAsk() }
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

  // MARK: Sharing a picture

  /// "Share" on a selected picture: the system share sheet with the picture (the original bytes, or its cropped pixels), anchored to it.
  private func sharePicture() {
    guard let host, let picture = selection.singlePicture, let area = selectedAreaOnGlass(host) else { return }
    let asset = picture.asset
    let placeholder = host.menuPictureData(for: asset).map { PictureShareItem.thumbnail(of: $0, crop: picture.crop) } ?? UIImage()
    let item = PictureShareItem(crop: picture.crop, placeholder: placeholder) { [weak host] in host?.menuPictureData(for: asset) }
    let sheet = UIActivityViewController(activityItems: [item], applicationActivities: nil)
    sheet.popoverPresentationController?.sourceView = host.menuContainer
    sheet.popoverPresentationController?.sourceRect = area
    sharedPicture = true
    host.menuPresent(sheet, animated: false, completion: nil)
  }

  /// A picture was handed to the share sheet (the readout's `shotMs` stays about screenshots; this is for tests).
  private(set) var sharedPicture = false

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

  // MARK: The screenshot: a form sheet with Cancel and Share (the flow of Goodnotes)

  /// `rect` of `page` padded a little and clipped to the page: the part a picture of a selected area shows.
  private func screenshotBox(page: PageID, rect: Rect) -> Rect {
    let padded = rect.insetBy(dx: -6, dy: -6)
    let size = selection.frame(of: page)?.rect.size ?? Vec2(padded.maxX, padded.maxY)
    let lo = Vec2(max(padded.minX, 0), max(padded.minY, 0)), hi = Vec2(min(padded.maxX, size.x), min(padded.maxY, size.y))
    return Rect(x: lo.x, y: lo.y, width: max(hi.x - lo.x, 0), height: max(hi.y - lo.y, 0))
  }

  /// Take Screenshot: the selected area's bounding box, paper and ruling included, drawn at the pixels the screen shows it with (capped:
  /// `ScreenshotPlan`) and put on a native form sheet AT ONCE (`ScreenshotViewController`); the PNG is encoded and written off the main thread
  /// meanwhile (`ScreenshotJob`). Cancel only takes the sheet down (the selection stays); Share opens the system share sheet from the share
  /// button (it has Copy, Save Image, ...). The sheet saves through the system: this app asks for no Photos permission.
  private func takeScreenshot() {
    guard screenshotSheet == nil, let host, let current = selection.selection else { return }
    let t0 = CACurrentMediaTime()
    let box = screenshotBox(page: current.page, rect: current.area)
    let ppu = ScreenshotPlan.pixelsPerUnit(areaSize: Vec2(box.width, box.height), zoom: host.menuCamera.zoom, screenScale: host.menuScreenScale)
    guard let image = host.menuPicture(page: current.page, rect: box, pixelsPerUnit: ppu)?.finish(), let cg = PNGEncoder.cgImage(image) else { return }
    lastShot = "\(image.width)x\(image.height)"
    let t1 = CACurrentMediaTime()
    let job = ScreenshotJob(image)
    let sheet = ScreenshotViewController(image: UIImage(cgImage: cg), job: job)
    sheet.onDismissed = { [weak self, weak sheet] in
      guard let self, self.screenshotSheet === sheet else { return }
      self.screenshotSheet = nil
      self.host?.menuDidAct()
    }
    sheet.onSharePresented = { [weak self] ms in
      self?.screenshotTimes["share"] = ms
      self?.refreshShotTimes()
    }
    screenshotSheet = sheet
    screenshotTimes = ["render": (t1 - t0) * 1000]
    host.menuPresent(sheet.inNavigationController(), animated: true) { [weak self] in
      self?.screenshotTimes["shown"] = (CACurrentMediaTime() - t0) * 1000
      self?.refreshShotTimes()
    }
    screenshotTimes["present"] = (CACurrentMediaTime() - t0) * 1000
    refreshShotTimes()
    job.whenReady { [weak self] _ in
      self?.screenshotTimes["encode"] = job.encodeMs
      self?.screenshotTimes["write"] = job.writeMs
      self?.refreshShotTimes()
    }
  }

  private func refreshShotTimes() {
    let order = ["render", "present", "shown", "encode", "write", "share"]
    lastShotMs = order.compactMap { key in screenshotTimes[key].map { "\(key):\(Int($0.rounded()))" } }.joined(separator: ",")
    host?.menuDidAct()
  }
}
#endif
