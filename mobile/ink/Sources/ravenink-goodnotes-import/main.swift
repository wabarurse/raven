import Foundation
import GoodnotesDecoder
let (doc, report) = try GoodnotesReader().read(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
print(doc.title, doc.pages.count, report.pages.map { "\($0.strokes)/\($0.lines)/\($0.tombstones)/\($0.unparsed.count)" }, report.removedPages.map { "\($0.strokes)/\($0.tombstones)" }, report.skippedKinds, report.unparsed, report.ignoredEntries)
for p in report.pages { print(p.unparsed) }
