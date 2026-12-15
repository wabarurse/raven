#if canImport(UIKit)
import Foundation
import InkCore

/// The template new notebooks and new pages start from, kept in the app's defaults. Step 1 has no
/// notebook storage (a notebook is built fresh at launch), so this is the one thing about page
/// templates that survives a relaunch: the template last picked, which the next launch gives
/// every page of its notebook and every page pulled in. A per-page template is saved with the
/// notebook once step 2 gives it a file.
public struct TemplatePreferences {
  public static let key = "ravenink.newPageTemplate"
  public static let fallback = PageTemplate.gridDark

  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  public var template: PageTemplate {
    get { defaults.string(forKey: Self.key).map(PageTemplate.init(string:)) ?? Self.fallback }
    nonmutating set { defaults.set(newValue.string, forKey: Self.key) }
  }
}
#endif
