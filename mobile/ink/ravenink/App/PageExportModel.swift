import UIKit
import InkCore
import InkLibrary
import InkRender

/// Files to hand to the system share sheet.
struct ShareItems: Identifiable {
  let id = UUID()
  let urls: [URL]
}

/// Pages out of a notebook: as a PDF or PNG files for the share sheet, or as pictures on the pasteboard ("Copy"). The notebook is saved first and the pages
/// are drawn from the saved package by the engine's renderer (`PageExporter`) on a background queue; the screens show `preparing` while it runs and the share
/// sheet when `items` is set. An observer-style model: the views watch it, none of them renders or touches a file.
@MainActor
final class PageExportModel: ObservableObject {
  @Published private(set) var preparing = false
  @Published var items: ShareItems?
  @Published var notice: String?

  private let library: NotebookLibrary
  private let queue = DispatchQueue(label: "ink.export", qos: .userInitiated)
  private var exporter: PageExporter?

  init(library: NotebookLibrary) { self.library = library }

  enum Kind { case pdf, images }

  /// `ids` nil: the whole notebook. Sets `items` when the files are ready.
  func export(_ model: NotebookScreenModel, title: String, ids: [PageID]? = nil, as kind: Kind) {
    guard !preparing else { return }
    model.close()   // saved: the pages are drawn from the package on disk
    let package = library.packageURL(model.id)
    guard FileManager.default.fileExists(atPath: package.path) else { notice = "This notebook is not saved yet."; return }
    preparing = true
    notice = nil
    let name = Self.fileName(title)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ravenink-export-\(UUID().uuidString)")
    Self.removeOldExports(keeping: directory)
    queue.async { [weak self] in
      let result = Result { () throws -> [URL] in
        try sharedExporter.get().export(notebook: package, pageIDs: ids, format: kind == .pdf ? .pdf : .png, name: name, into: directory)
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.preparing = false
        switch result {
        case .success(let urls): self.items = urls.isEmpty ? nil : ShareItems(urls: urls)
        case .failure(let error): self.notice = "Could not export: \(error)"
        }
      }
    }
  }

  /// "Copy": the pages as pictures on the pasteboard (paste them into any app, or a picture into a notebook).
  func copy(_ model: NotebookScreenModel, ids: [PageID]) {
    guard !preparing else { return }
    model.close()
    let package = library.packageURL(model.id)
    guard FileManager.default.fileExists(atPath: package.path) else { notice = "This notebook is not saved yet."; return }
    preparing = true
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ravenink-copy-\(UUID().uuidString)")
    queue.async { [weak self] in
      let result = Result { () throws -> [Data] in
        let urls = try sharedExporter.get().export(notebook: package, pageIDs: ids, format: .png, name: "page", into: directory, pixelsPerUnit: 1.5)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try urls.map { try Data(contentsOf: $0) }
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.preparing = false
        switch result {
        case .success(let pictures): UIPasteboard.general.images = pictures.compactMap { UIImage(data: $0) }
        case .failure(let error): self.notice = "Could not copy: \(error)"
        }
      }
    }
  }

  /// The files of earlier exports (the share sheet has long finished with them): a 50-page PDF is tens of MB, kept in tmp until the system clears it.
  private static func removeOldExports(keeping current: URL) {
    let tmp = FileManager.default.temporaryDirectory
    for name in (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? [] where name.hasPrefix("ravenink-export-") && name != current.lastPathComponent {
      try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name))
    }
  }

  /// A file name from a title: no slashes, not empty.
  static func fileName(_ title: String) -> String {
    let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "Notebook" : String(cleaned.prefix(80))
  }
}

private let sharedExporter = Lazy { try PageExporter() }

/// A value made on first use, once, from any thread.
private final class Lazy<T>: @unchecked Sendable {
  private let make: () throws -> T
  private let lock = NSLock()
  private var value: Result<T, Error>?

  init(_ make: @escaping () throws -> T) { self.make = make }

  func get() throws -> T {
    lock.lock(); defer { lock.unlock() }
    if let value { return try value.get() }
    let made = Result { try make() }
    value = made
    return try made.get()
  }
}
