import Foundation
import InkCore
import InkLibrary

/// `-RAVENINK_SEED_FOLDERS 1` (a UI-test run): a library with a small tree of folders and some notebooks in it, for the folder UI tests and the screenshots.
///   math117 / Problem Sets / Problem Set 1…4, math117 / Lectures / Lecture 1…3, math117 / Syllabus, Reading / Paper A…B, an empty "Ideas", and three notebooks at the top.
enum FolderSeed {
  static func run(on library: NotebookLibrary) {
    guard library.folders.isEmpty, library.records.isEmpty else { return }
    func notebook(_ title: String, _ folder: UUID?, _ template: PageTemplate = .gridDark) {
      _ = try? library.create(title: title, template: template, in: folder)
    }
    guard let math = try? library.createFolder(name: "math117"),
          let sets = try? library.createFolder(name: "Problem Sets", in: math.id),
          let lectures = try? library.createFolder(name: "Lectures", in: math.id),
          let reading = try? library.createFolder(name: "Reading") else { return }
    _ = try? library.createFolder(name: "Ideas")
    for n in 1...4 { notebook("Problem Set \(n)", sets.id) }
    for n in 1...3 { notebook("Lecture \(n)", lectures.id, .blankLight) }
    notebook("Syllabus", math.id, .blankLight)
    notebook("Paper A", reading.id)
    notebook("Paper B", reading.id, .blankLight)
    notebook("Scratch", nil)
    notebook("Meeting notes", nil, .blankLight)
    notebook("Sketchbook", nil)
  }
}
