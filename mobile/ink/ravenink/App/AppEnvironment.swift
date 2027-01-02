import Foundation
import InkCore
import InkLibrary
import InkUI

/// What the app is built from, made once at launch from the launch flags: where the library lives, which defaults it uses, which server
/// a test run may reach. (A test run keeps nothing of the owner's: its library is a throwaway one in the temporary directory, its settings a suite of
/// their own, and without `RAVEN_TEST_API_URL` it has no server at all.)
struct AppEnvironment {
  let options: InkLaunchOptions
  let library: NotebookLibrary
  let tabs: OpenTabs
  let settings: SyncSettings
  let ask: AskSettings
  let previews: PreviewService
  let presets: ToolPresets
  let scans: ScansModel
  let scratch: Bool
  let defaults: UserDefaults
  let export: PageExportModel

  @MainActor
  static func make(options: InkLaunchOptions = .current) throws -> AppEnvironment {
    let testRun = options.uiTest
    let scratch = testRun && !options.libraryTest
    let defaults = testRun ? (UserDefaults(suiteName: "ravenink.uitest.app") ?? .standard) : UserDefaults.standard
    let root: URL
    if testRun {
      root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenink-uitest-library")
      if options.fresh || scratch { try? FileManager.default.removeItem(at: root) }
      if options.fresh { defaults.removePersistentDomain(forName: "ravenink.uitest.app") }
    } else {
      root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ink-library")
    }
    let library = try NotebookLibrary(root: root)
    if !testRun { LegacyMigration.run(library: library, legacy: InkNotebookContext.notebookURL(InkNotebookContext.defaultNotebookName)) }

    let testURL = ProcessInfo.processInfo.environment["RAVEN_TEST_API_URL"] ?? UserDefaults.standard.string(forKey: "RAVEN_TEST_API_URL")
    if !testRun { LegacyApiToken.purge() }
    let settings = SyncSettings(defaults: defaults, isTestRun: testRun, testURL: testURL)
    let ask = AskSettings(defaults: defaults, isTestRun: testRun, launchAddress: options.fakeOrca)
    let tabs = OpenTabs(persistence: testRun ? MemoryTabPersistence() : DefaultsTabPersistence(defaults: defaults))
    return AppEnvironment(
      options: options, library: library, tabs: tabs, settings: settings, ask: ask, previews: PreviewService(library: library, directory: testRun ? FileManager.default.temporaryDirectory.appendingPathComponent("ravenink-uitest-previews") : nil),
      presets: ToolPresets(defaults: defaults, selectedPen: PenConfigurationStore(defaults: defaults).configuration.thickness, selectedEraser: EraserConfigurationStore(defaults: defaults).configuration.size), scans: ScansModel(store: ScanStore(root: root), source: ScanSources.makeDefault(options: options)), scratch: scratch, defaults: defaults, export: PageExportModel(library: library))
  }
}
