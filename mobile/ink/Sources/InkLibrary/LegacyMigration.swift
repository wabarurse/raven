import Foundation

/// The earlier builds kept ONE notebook, `Documents/notebook.inkbook` (the test notebook of the engine's PRs). The first launch of the library
/// moves it into the library as a notebook of its own, so the owner's writing is still there. Once: the library remembers it ran (also when
/// there was nothing to move), and the old directory is moved, never copied, so a notebook cannot exist twice.
public enum LegacyMigration {
  public static let legacyTitle = "Notebook"

  /// Returns the record made, if a notebook was moved.
  @discardableResult
  public static func run(library: NotebookLibrary, legacy: URL) -> NotebookRecord? {
    guard !library.legacyMigrated else { return nil }
    guard FileManager.default.fileExists(atPath: legacy.appendingPathComponent("manifest.rinkm").path) else {
      library.legacyMigrated = true
      return nil
    }
    // A notebook that cannot be moved or read stays where it is (the next launch tries again: the flag is only set on success or absence).
    guard let record = try? library.adopt(directory: legacy, title: legacyTitle) else { return nil }
    library.legacyMigrated = true
    return record
  }
}
