#if canImport(UIKit)
import Foundation
import InkCore

/// Launch flags, read from the process's arguments (`-RAVENINK_UI_TEST 1`), so UI tests and a
/// reviewer can start the app in a known state.
///
///   -RAVENINK_UI_TEST 1      publish the readout label (camera, pages, frame statistics, content)
///   -RAVENINK_HUD 1          start with the debug HUD visible
///   -RAVENINK_PAGES n        a notebook of n pages (default 5)
///   -RAVENINK_START bottom   open at the end of the notebook (default: top)
///   -RAVENINK_STROKES n      fill every page with n generated handwriting strokes
///   -RAVENINK_CALIBRATION 1  page 1 is blank paper with the calibration pattern (handwriting goes below it)
///   -RAVENINK_SEED n         seed of the generated strokes (default 1; page i uses seed + i)
///   -RAVENINK_SAVE name      after the content is made, save the notebook to Documents/name
///   -RAVENINK_LOAD name      open Documents/name instead of generating content
public struct InkLaunchOptions: Equatable {
  public var uiTest = false
  public var hud = false
  public var pageCount = 5
  public var startAtBottom = false
  public var strokesPerPage = 0
  public var calibration = false
  public var seed: UInt64 = 1
  public var saveName: String?
  public var loadName: String?

  public init() {}

  public static var current: InkLaunchOptions { InkLaunchOptions(defaults: .standard) }

  public init(defaults: UserDefaults) {
    uiTest = defaults.bool(forKey: "RAVENINK_UI_TEST")
    hud = defaults.bool(forKey: "RAVENINK_HUD")
    let pages = defaults.integer(forKey: "RAVENINK_PAGES")
    if pages > 0 { pageCount = min(pages, 5000) }
    startAtBottom = defaults.string(forKey: "RAVENINK_START") == "bottom"
    strokesPerPage = min(max(defaults.integer(forKey: "RAVENINK_STROKES"), 0), 50_000)
    calibration = defaults.bool(forKey: "RAVENINK_CALIBRATION")
    let seed = defaults.integer(forKey: "RAVENINK_SEED")
    if seed > 0 { self.seed = UInt64(seed) }
    saveName = defaults.string(forKey: "RAVENINK_SAVE")
    loadName = defaults.string(forKey: "RAVENINK_LOAD")
  }

  /// The notebook these options ask for: `pageCount` grid pages, the first blank for the calibration.
  public func makeDocument() -> Document {
    let document = Document(pageCount: pageCount)
    if calibration {
      var pages = document.pages
      pages[0] = Page(id: pages[0].id, size: pages[0].size, paper: PaperTemplate.blank.makePaper())
      return Document(pages: pages)
    }
    return document
  }
}
#endif
