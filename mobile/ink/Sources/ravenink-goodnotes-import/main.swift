import Foundation
import GoodnotesImport

exit(ImportCommand.run(Array(CommandLine.arguments.dropFirst())) { print($0) })
