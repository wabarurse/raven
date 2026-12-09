import PencilKit
import UIKit
import XCTest
@testable import ravenh

/// The stroke → page → notebook model (`ravenh/Canvas/Model`): pens and their
/// PencilKit mapping, the page-relative grid, page backgrounds, the palette
/// seam and the notebook load-progress arithmetic.
@MainActor
final class CanvasModelTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  // MARK: Grid

  func testGridIsAFixedCellCountPerPageWhateverItsSize() {
    let grid = PageGrid.goodNotes
    XCTAssertEqual(grid.cellsAcross, 37.4, accuracy: 0.0001)
    // Letter (612 × 792): the sample's ≈ 37.4 × 48.4 cells.
    let letter = grid.cells(pageSize: CGSize(width: 612, height: 792))
    XCTAssertEqual(letter.across, 37.4, accuracy: 0.001)
    XCTAssertEqual(letter.down, 48.4, accuracy: 0.05)
    // The same page drawn at 3× (zoomed): same cells, 3× the pitch.
    let zoomed = grid.cells(pageSize: CGSize(width: 612 * 3, height: 792 * 3))
    XCTAssertEqual(zoomed.across, letter.across, accuracy: 0.001)
    XCTAssertEqual(zoomed.down, letter.down, accuracy: 0.001)
    XCTAssertEqual(grid.pitch(pageWidth: 1836), grid.pitch(pageWidth: 612) * 3, accuracy: 0.0001)
  }

  func testGridCountIsAParameter() {
    let coarse = PageGrid(cellsAcross: 20)
    XCTAssertEqual(coarse.pitch(pageWidth: 600), 30, accuracy: 0.0001)
    XCTAssertEqual(coarse.cells(pageSize: CGSize(width: 600, height: 900)).down, 30, accuracy: 0.0001)
    XCTAssertEqual(PageGrid(cellsAcross: 0).cellsAcross, 1, "a degenerate count is clamped, never divides by zero")
  }

  func testGridLineWidthScalesWithThePageButNeverVanishes() {
    let grid = PageGrid.goodNotes
    XCTAssertEqual(grid.lineWidth(pageWidth: 1688), 2, accuracy: 0.0001, "2 px on the sample's 1688 px page")
    XCTAssertEqual(grid.lineWidth(pageWidth: 3376), 4, accuracy: 0.0001)
    XCTAssertEqual(grid.lineWidth(pageWidth: 100), PageGrid.minimumLineWidth)
  }

  func testGridLinesSitOnThePhasedLattice() {
    let grid = PageGrid(cellsAcross: 10, lineWidthFraction: 0)
    // pitch 10 on a 100-wide page, lattice anchored at 3.
    XCTAssertEqual(grid.lines(from: 0, to: 35, phase: 3, pageWidth: 100), [3, 13, 23, 33])
    XCTAssertEqual(grid.lines(from: 13, to: 13, phase: 3, pageWidth: 100), [13])
    XCTAssertEqual(grid.lines(from: -12, to: 0, phase: 3, pageWidth: 100), [-7])
    XCTAssertEqual(grid.lines(from: 5, to: 4, phase: 0, pageWidth: 100), [])
  }

  /// A mounted grid page draws `cellsAcross` cells across its own width, at
  /// any page size — the grid follows the page, not the screen.
  func testMountedGridPageDrawsTheFixedCellCount() async throws {
    for width in [390.0, 834.0] {
      let controller = HnoteCanvasController(layout: .pages)
      controller.ground.frame = CGRect(x: 0, y: 0, width: width, height: 700)
      host.addSubview(controller.ground)
      defer { controller.ground.removeFromSuperview() }
      controller.ground.layoutIfNeeded()
      let page = HnotePage(id: "grid-\(Int(width))", hnoteId: "nb", position: 0, drawingUrl: nil, previewUrl: nil, backgroundUrl: nil, template: "grid-dark", images: [], createdAt: "", updatedAt: "")
      controller.setPages([page])
      controller.ground.layoutIfNeeded()
      let deadline = Date().addingTimeInterval(3)
      while controller.ground.pageViews[page.id]?.bounds.width ?? 0 <= 0, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
      let view = try XCTUnwrap(controller.ground.pageViews[page.id])
      let pitch = try XCTUnwrap(view.gridPitch, "a grid template has a pitch")
      XCTAssertEqual(view.bounds.width / pitch, PageGrid.goodNotes.cellsAcross, accuracy: 0.01, "page \(view.bounds.width) wide")
      XCTAssertEqual(view.backgroundColor, CanvasPalette.current.pageDark)
    }
  }

  // MARK: Page background (factory)

  func testBackgroundFactoryParsesEveryTemplate() {
    let p = CanvasPalette.standard
    let cases: [(String, Bool, String)] = [
      ("", false, "none"), ("blank", false, "none"), ("grid", false, "grid"), ("lined", false, "lined"),
      ("dark", true, "none"), ("grid-dark", true, "grid"), ("lined-dark", true, "lined"), ("unknown", false, "none"),
    ]
    for (template, dark, ruling) in cases {
      let bg = PageBackground(template: template, palette: p)
      XCTAssertEqual(bg.isDark, dark, template)
      let kind: String
      switch bg.ruling { case .none: kind = "none"; case .grid: kind = "grid"; case .lined: kind = "lined" }
      XCTAssertEqual(kind, ruling, template)
      XCTAssertEqual(bg.fill, dark ? p.pageDark : p.pageLight, template)
    }
    XCTAssertEqual(PageBackground(template: "").template, "blank")
    XCTAssertEqual(PageBackground(template: "grid", grid: PageGrid(cellsAcross: 12)).ruling, .grid(PageGrid(cellsAcross: 12)))
  }

  func testRulingDrawsLinesInsideTheRect() throws {
    let bg = PageBackground(template: "grid-dark", grid: PageGrid(cellsAcross: 10, lineWidthFraction: 0.01))
    let size = CGSize(width: 100, height: 100)
    let ctx = try XCTUnwrap(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bg.drawRuling(in: CGRect(origin: .zero, size: size), context: ctx, pageWidth: 100)
    let image = try XCTUnwrap(ctx.makeImage())
    let data = try XCTUnwrap(image.dataProvider?.data as Data?)
    let alpha = { (x: Int, y: Int) -> UInt8 in data[y * image.bytesPerRow + x * 4 + 3] }
    XCTAssertGreaterThan(alpha(10, 55), 0, "a vertical line at x = 10")
    XCTAssertGreaterThan(alpha(55, 10), 0, "a horizontal line at y = 10")
    XCTAssertEqual(alpha(15, 15), 0, "a cell's inside stays clear")
  }

  // MARK: Palette seam

  func testThemeIsInstalledIntoTheCanvasPalette() {
    let installed = Theme.UIKit.canvasPalette
    XCTAssertEqual(installed.pageDark, Theme.UIKit.pageDark)
    XCTAssertEqual(installed.gridLineDark, Theme.UIKit.gridLineDark)
    XCTAssertEqual(installed.ground, Theme.UIKit.canvasGround)
    // The app installs it at launch (the unit tests run hosted in the app).
    XCTAssertEqual(CanvasPalette.current.pageDark, Theme.UIKit.pageDark)
    XCTAssertEqual(CanvasPalette.current.gridLineDark, Theme.UIKit.gridLineDark)
    // The standalone default agrees with the theme on the paper and its grid.
    XCTAssertEqual(CanvasPalette.standard.pageDark, Theme.UIKit.pageDark)
    XCTAssertEqual(CanvasPalette.standard.gridLineDark, Theme.UIKit.gridLineDark)
  }

  /// The lasso, selection border / handles and the armed pull-to-add hint are
  /// raven violet (the chrome's accent), not iOS blue.
  func testCanvasSelectionChromeIsRavenViolet() {
    XCTAssertEqual(Theme.UIKit.canvasPalette.accent, Theme.UIKit.accent)
    XCTAssertEqual(CanvasPalette.current.accent, Theme.UIKit.accent)
    XCTAssertEqual(CanvasPalette.standard.accent, Theme.UIKit.accent)
    XCTAssertNotEqual(CanvasPalette.current.accent, UIColor.systemBlue)
  }

  func testInksStartWithWhiteAndCarryTheSampleColours() {
    XCTAssertEqual(CanvasPalette.inks.first?.label, "white")
    let hexes = Set(CanvasPalette.inks.map { $0.hex.uppercased() })
    for sample in ["#F3F3F3", "#F7B382", "#65B4F1", "#FC7E9C"] { XCTAssertTrue(hexes.contains(sample), sample) }
    XCTAssertEqual(CanvasConstants.colors.first?.hex, "#F3F3F3", "the toolbar's first swatch is the white pen")
  }

  // MARK: Pens (strategy + factory)

  func testFountainPenMapsToASharpPencilKitPen() {
    let tool = PenFactory.tool(for: Pen(nib: .fountain, colorHex: "#F3F3F3", width: 2), displayScale: 1)
    XCTAssertEqual(tool.inkType, .pen, "PencilKit's .fountainPen is an azimuth chisel; the sharp round nib is .pen")
    XCTAssertEqual(tool.width, PenNib.fountain.pencilKitWidth(nominal: 2), accuracy: 0.0001)
    var white: CGFloat = 0
    tool.color.getWhite(&white, alpha: nil)
    XCTAssertGreaterThan(white, 0.9)
    XCTAssertEqual(PenFactory.tool(for: Pen(nib: .calligraphy, colorHex: "#000000", width: 2), displayScale: 1).inkType, .fountainPen)
    XCTAssertEqual(PenFactory.tool(for: Pen(nib: .monoline, colorHex: "#000000", width: 2), displayScale: 1).inkType, .monoline)
  }

  func testEraserRadiusScalesWithPageDisplayScale() {
    let eraser = EraserConfig(mode: .partial, size: .medium)
    for scale: CGFloat in [0.5, 1, 3] {
      XCTAssertEqual(eraser.pageRadius(displayScale: scale) / scale, eraser.width / 2, accuracy: 0.0001)
    }
  }

  func testPenWidthIsPageSizedInsideTheInksValidRange() {
    let pen = Pen(nib: .fountain, colorHex: "#65B4F1", width: 3)
    let at1 = PenFactory.tool(for: pen, displayScale: 1).width
    let at2 = PenFactory.tool(for: pen, displayScale: 2).width
    XCTAssertEqual(at2, min(at1 * 2, PKInkingTool.InkType.pen.validWidthRange.upperBound), accuracy: 0.0001, "baked zoom scales the canvas width; page width stays constant")
    let range = PKInkingTool.InkType.pen.validWidthRange
    XCTAssertEqual(PenFactory.tool(for: Pen(nib: .fountain, colorHex: "#000000", width: 10_000), displayScale: 1).width, range.upperBound, accuracy: 0.0001)
    XCTAssertEqual(PenFactory.tool(for: Pen(nib: .fountain, colorHex: "#000000", width: 0.00001), displayScale: 1).width, range.lowerBound, accuracy: 0.0001)
    var fallback: CGFloat = 1
    PenFactory.tool(for: Pen(nib: .fountain, colorHex: "nonsense", width: 2), displayScale: 1).color.getWhite(&fallback, alpha: nil)
    XCTAssertEqual(fallback, 0, accuracy: 0.001, "a bad hex falls back to black")
  }

  // MARK: Notebook load progress

  func testLoadProgressAggregatesEveryPage() {
    XCTAssertEqual(NotebookLoadProgress(states: []).state, "loading", "no pages yet is not ready")
    XCTAssertEqual(NotebookLoadProgress(states: []).fraction, 0)
    let partial = NotebookLoadProgress(states: ["ready", "loading", "ready", "loading"])
    XCTAssertEqual(partial.state, "loading")
    XCTAssertEqual(partial.fraction, 0.5)
    XCTAssertEqual(partial.loading, 2)
    XCTAssertEqual(NotebookLoadProgress(states: ["ready", "ready"]).state, "ready")
    let failed = NotebookLoadProgress(states: ["ready", "failed"])
    XCTAssertEqual(failed.state, "failed")
    XCTAssertEqual(failed.fraction, 1, "a failed page is settled")
    XCTAssertEqual(NotebookLoadProgress(states: ["failed", "loading"]).state, "loading", "still loading wins over failed")
  }
}
