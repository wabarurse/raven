#if canImport(UIKit)
import UIKit
import InkCore
import InkRender

/// Everything about the selection's menu that is not the lasso itself: where the menu sits, which buttons it shows, what each button
/// does (cut, copy, duplicate, delete, paste, the picture of the selection in the system share sheet), and the picture's render. The
/// notebook view controller only wires it to the screen; it asks this object whether a touch is the menu's and when to place it.
///
/// It depends on what it needs of the screen through `Host` (the camera, whether anything is moving, the renderer's picture, a place to
/// present the share sheet), never on the view controller, so it can be driven by a test host.
final class SelectionMenuController {
  /// What the menu needs of the notebook screen.
  protocol Host: AnyObject {
    /// The view the menu sits in (its bounds keep the menu on screen).
    var menuContainer: UIView { get }
    var menuCamera: Camera { get }
    /// The top strip (view points) the app's toolbar covers.
    var menuTopClearance: Double { get }
    /// Nothing is moving the page and no tool is working: the only time the menu is shown.
    var menuIsStill: Bool { get }
    /// A tool is working (a finger is moving the selection, a stroke is being drawn).
    var menuToolIsBusy: Bool { get }
    /// The GPU part of a picture of `rect` of `page` (the renderer the screen uses); `finish` it on any queue.
    func menuPicture(page: PageID, rect: Rect, pixelsPerUnit: Double) -> NotebookRenderer.PendingImage?
    func menuPresent(_ controller: UIViewController)
    /// An action changed something the screen shows (the readout, the toolbar).
    func menuDidAct()
  }

  let view = SelectionMenuView()
  private let selection: SelectionController
  /// Set by the screen once it exists (the screen creates this object while it is being built).
  weak var host: Host?
  /// The size of the last picture (the readout's `shot`).
  private(set) var lastShot = "none"

  init(selection: SelectionController) {
    self.selection = selection
    view.onAction = { [weak self] action, button in self?.perform(action, from: button) }
    selection.imageProvider = { [weak self] page, rect in self?.makePictureEncoder(page: page, rect: rect) }
  }

  var isVisible: Bool { !view.isHidden }

  /// Whether a touch is on the menu (the canvas's recognizers leave such a touch to the menu).
  func owns(_ touch: UITouch) -> Bool { touch.view?.isDescendant(of: view) ?? false }

  // MARK: Placing

  /// Shows the menu next to the selection box (above its rotate handle, or below the box when there is no room), or "paste" at the place of
  /// a tap on empty paper; hidden while the selection is lifted, a stroke is being drawn or the page is moving.
  func update() {
    guard let host else { return }
    let state = selection.state
    let camera = host.menuCamera
    let container = host.menuContainer.bounds
    let still = host.menuIsStill && !state.isLifted && !selection.hasPendingDrop
    if still, let current = state.selection, let frame = selection.frame(of: current.page) {
      let geometry = SelectionGeometry(base: current.bounds, pageOrigin: frame.rect.origin, topClearance: host.menuTopClearance)
      let corners = geometry.viewCorners(camera)
      let handle = geometry.rotateHandle(camera)
      view.actions = [.screenshot, .cut, .copy, .duplicate, .delete]
      let left = corners.map { $0.x }.min() ?? 0, right = corners.map { $0.x }.max() ?? 0
      let bottom = corners.map { $0.y }.max() ?? 0
      view.place(
        above: CGPoint(x: (left + right) / 2, y: min(handle.y, corners.map { $0.y }.min() ?? handle.y) - 12), inside: container,
        below: CGPoint(x: (left + right) / 2, y: bottom + 14))
      view.isHidden = false
    } else if still, state.selection == nil, let point = state.pasteOffer, selection.hasClip {
      let at = camera.viewPoint(fromNotebook: point)
      view.actions = [.paste]
      view.place(above: CGPoint(x: at.x, y: at.y), inside: container, below: CGPoint(x: at.x, y: at.y))
      view.isHidden = false
    } else {
      view.isHidden = true
    }
  }

  // MARK: Acting

  private func perform(_ action: SelectionAction, from button: UIView) {
    // Not while a finger is moving the selection or its drop is waiting (the other finger of a two-finger touch that began on the menu).
    guard let host, !host.menuToolIsBusy, !selection.state.isLifted, !selection.hasPendingDrop else { return }
    switch action {
    case .screenshot: shareScreenshot(from: button)
    case .cut: selection.cut()
    case .copy: selection.copy()
    case .duplicate: selection.duplicate()
    case .delete: selection.delete()
    case .paste: if let point = selection.state.pasteOffer { selection.paste(at: point) }
    }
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
    let padded = rect.insetBy(dx: -6, dy: -6)
    let size = selection.frame(of: page)?.rect.size ?? Vec2(padded.maxX, padded.maxY)
    let lo = Vec2(max(padded.minX, 0), max(padded.minY, 0)), hi = Vec2(min(padded.maxX, size.x), min(padded.maxY, size.y))
    let box = Rect(x: lo.x, y: lo.y, width: max(hi.x - lo.x, 0), height: max(hi.y - lo.y, 0))
    guard let pending = host.menuPicture(page: page, rect: box, pixelsPerUnit: Self.imageScale(for: box)) else { return nil }
    lastShot = "\(pending.width)x\(pending.height)"
    return { PNGEncoder.encode(pending.finish()) }
  }

  /// The selection's bounding box, paper and ruling included, as a PNG in the system share sheet (save to Photos, copy, AirDrop, ...).
  /// The sheet saves through the system: this app asks for no Photos permission.
  private func shareScreenshot(from source: UIView) {
    guard let current = selection.selection, let encode = makePictureEncoder(page: current.page, rect: current.bounds) else { return }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let png = encode() else { return }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("ravenink-selection-\(Int(Date().timeIntervalSince1970)).png")
      guard (try? png.write(to: url, options: .atomic)) != nil else { return }
      DispatchQueue.main.async {
        guard let self, let host = self.host else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        host.menuPresent(sheet)
      }
    }
  }
}
#endif
