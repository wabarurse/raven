#if canImport(UIKit)
import Foundation
import InkCore

/// Launch flags, read from the process's arguments (`-RAVENINK_UI_TEST 1`), so UI tests and a
/// reviewer can start the app in a known state.
///
///   -RAVENINK_UI_TEST 1      publish the readout label (camera, pages, frame statistics)
///   -RAVENINK_HUD 1          start with the debug HUD visible
///   -RAVENINK_PAGES n        a notebook of n pages (default 5)
///   -RAVENINK_START bottom   open at the end of the notebook (default: top)
///   -RAVENINK_TEMPLATE grid  every page starts from this template string (ravenh's: blank, grid,
///                            lined, dark, grid-dark, lined-dark); default: the last one picked,
///                            else grid-dark. A UI-test run never saves its picks.
public struct InkLaunchOptions: Equatable {
  public var uiTest = false
  public var hud = false
  public var pageCount = 5
  public var startAtBottom = false
  public var template: String?

  public init() {}

  public static var current: InkLaunchOptions { InkLaunchOptions(defaults: .standard) }

  public init(defaults: UserDefaults) {
    uiTest = defaults.bool(forKey: "RAVENINK_UI_TEST")
    hud = defaults.bool(forKey: "RAVENINK_HUD")
    let pages = defaults.integer(forKey: "RAVENINK_PAGES")
    if pages > 0 { pageCount = min(pages, 5000) }
    startAtBottom = defaults.string(forKey: "RAVENINK_START") == "bottom"
    template = defaults.string(forKey: "RAVENINK_TEMPLATE")
  }

  /// The template the notebook's pages start from.
  public func initialTemplate(preferences: TemplatePreferences = TemplatePreferences()) -> PageTemplate {
    template.map(PageTemplate.init(string:)) ?? preferences.template
  }
}
#endif
