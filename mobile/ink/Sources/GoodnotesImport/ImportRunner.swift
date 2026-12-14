import Foundation
import GoodnotesDecoder
import InkCore
import InkLibrary

/// What importing one file did.
public struct ImportResult {
  public var source: URL
  public var title = ""
  /// The package written (nil when the import stopped before writing).
  public var package: URL?
  public var decode = DecodeReport()
  public var pages: [ConvertedPageReport] = []
  public var libraryRecord: NotebookRecord?
  public var error: String?

  /// Clean means: read without a record the decoder does not understand, converted, written and read back.
  public var succeeded: Bool { error == nil && decode.isClean && package != nil }
}

/// Imports `.goodnotes` files: decode, convert, write a package. Never touches the network (this module has no networking and the library it can adopt into is a
/// directory on disk; the app's sync engine, not this code, is what would upload an adopted notebook).
public struct ImportRunner {
  public var options: ConversionOptions
  public var outputDirectory: URL
  public var overwrite: Bool
  /// When set, the written notebook is also copied into this library root (the app's `NotebookLibrary` directory) so the app lists it.
  public var libraryRoot: URL?

  public init(options: ConversionOptions = ConversionOptions(), outputDirectory: URL, overwrite: Bool = false, libraryRoot: URL? = nil) {
    self.options = options
    self.outputDirectory = outputDirectory
    self.overwrite = overwrite
    self.libraryRoot = libraryRoot
  }

  /// The `.goodnotes` files at `input`: the file itself, or those in a folder (sub-folders included), sorted by path.
  public static func sources(at input: URL) throws -> [URL] {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: input.path, isDirectory: &isDirectory) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: input.path]) }
    guard isDirectory.boolValue else { return [input] }
    let walker = FileManager.default.enumerator(at: input, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    var found: [URL] = []
    while let url = walker?.nextObject() as? URL { if url.pathExtension.lowercased() == "goodnotes" { found.append(url) } }
    return found.sorted { $0.path < $1.path }
  }

  public func run(input: URL) throws -> [ImportResult] {
    var used: Set<String> = []
    return try Self.sources(at: input).map { importFile($0, used: &used) }
  }

  public func importFile(_ source: URL, used: inout Set<String>) -> ImportResult {
    var result = ImportResult(source: source)
    do {
      let (document, decoded) = try GoodnotesReader(keepRemovedPages: options.includeRemovedPages).read(contentsOf: source)
      result.title = document.title
      result.decode = decoded
      let converted = try GoodnotesConverter(options: options).convert(document)
      result.pages = converted.pageReports
      guard decoded.isClean else {
        result.error = "\(decoded.pages.reduce(0) { $0 + $1.unparsed.count } + decoded.unparsed.count) record(s) the decoder does not understand: nothing written"
        return result
      }
      let package = outputDirectory.appendingPathComponent(Self.uniqueName(for: document.title, used: &used) + ".inkbook")
      try NotebookWriter.write(converted, to: package, overwrite: overwrite)
      result.package = package
      if let libraryRoot { result.libraryRecord = try Self.adopt(package: package, title: document.title, into: libraryRoot) }
    } catch {
      result.error = "\(error)"
    }
    return result
  }

  /// Copies the package into the library (the library moves what it adopts, so it takes a copy and the written package stays where it is).
  static func adopt(package: URL, title: String, into root: URL) throws -> NotebookRecord {
    let library = try NotebookLibrary(root: root)
    let staging = root.appendingPathComponent(".import-\(UUID().uuidString).inkbook")
    try FileManager.default.copyItem(at: package, to: staging)
    return try library.adopt(directory: staging, title: title)
  }

  static func uniqueName(for title: String, used: inout Set<String>) -> String {
    let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
    var base = title.components(separatedBy: illegal).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    if base.isEmpty || base.hasPrefix(".") { base = "Goodnotes import" }
    var name = base
    var n = 2
    while used.contains(name.lowercased()) {
      name = "\(base) \(n)"
      n += 1
    }
    used.insert(name.lowercased())
    return name
  }
}
