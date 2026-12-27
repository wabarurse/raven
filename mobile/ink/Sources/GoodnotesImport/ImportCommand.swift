import Foundation

/// The command line of `ravenink-goodnotes-import`, as a function so the tests run it: arguments in, text out, exit status back.
public enum ImportCommand {
  public static let usage = """
    usage: ravenink-goodnotes-import <file.goodnotes | folder> --out <dir> [options]

    Converts .goodnotes files to ravenink notebook packages (<title>.inkbook) in <dir> and prints a report per page.
    It is a DRY RUN: it only writes the packages under --out and prints; it makes no network call and touches no library or server.

    options:
      --out <dir>               where the packages go (required)
      --overwrite               replace a package that is already there
      --keep-units              keep Goodnotes' page units (default: scale each page to ravenink's point units, Letter = 612 x 792)
      --include-removed-pages   keep the pages the document has in its trash
      --into-library <dir>      also copy each notebook into this ravenink library directory (local files only; the app uploads it when it next syncs)
      --title <text>            name the notebook this instead of the document's own title (one file only; the notebook's id does not depend on it)
      --strict                  fail (exit 1, write nothing for that file) when any record is not understood; by default such records are left out,
                                reported per page, kept in <name>.unknown-records.json beside the package, and the rest of the notebook is converted
      --list-types              print what the importer does with each Goodnotes item type, and stop
      -h, --help                this text

    exit status: 0 all files converted; 1 any file failed (with --strict, or held a record the decoder does not understand); 2 usage.
    """

  public static func run(_ arguments: [String], print out: (String) -> Void) -> Int32 {
    var input: String?
    var output: String?
    var libraryRoot: String?
    var options = ConversionOptions()
    var overwrite = false
    var i = 0
    func value(_ flag: String) -> String? {
      guard i + 1 < arguments.count else {
        out("\(flag) needs a value\n\n\(usage)")
        return nil
      }
      i += 1
      return arguments[i]
    }
    while i < arguments.count {
      switch arguments[i] {
      case "-h", "--help":
        out(usage)
        return 0
      case "--list-types":
        out(ImportReportFormatter.typeTable)
        return 0
      case "--out":
        guard let v = value("--out") else { return 2 }
        output = v
      case "--into-library":
        guard let v = value("--into-library") else { return 2 }
        libraryRoot = v
      case "--title":
        guard let v = value("--title") else { return 2 }
        options.title = v
      case "--overwrite": overwrite = true
      case "--strict": options.strict = true
      case "--keep-units": options.scaling = .keepUnits
      case "--include-removed-pages": options.includeRemovedPages = true
      case let flag where flag.hasPrefix("-"):
        out("unknown option \(flag)\n\n\(usage)")
        return 2
      default:
        guard input == nil else {
          out("one input only (a file or a folder)\n\n\(usage)")
          return 2
        }
        input = arguments[i]
      }
      i += 1
    }
    guard let input, let output else {
      out(usage)
      return 2
    }
    let runner = ImportRunner(options: options, outputDirectory: URL(fileURLWithPath: output), overwrite: overwrite, libraryRoot: libraryRoot.map { URL(fileURLWithPath: $0) })
    let results: [ImportResult]
    do { results = try runner.run(input: URL(fileURLWithPath: input)) } catch {
      out("cannot read \(input): \(error)")
      return 1
    }
    guard !results.isEmpty else {
      out("no .goodnotes files at \(input)")
      return 1
    }
    for r in results { out(ImportReportFormatter.text(r)) }
    let failed = results.filter { !$0.succeeded }.count
    out("\(results.count) file(s), \(results.count - failed) converted, \(failed) failed")
    return failed == 0 ? 0 : 1
  }
}
