import Foundation
@testable import SwiftLedger
import Testing

/// A commodity alias hledger 2.0 refuses is refused at the line hledger
/// names: the first line declaring an alias two commodities share, the line
/// declaring aliases for a commodity that is an alias itself, and the line
/// of an alias with no symbol or a quantity of zero, in the file it is in.
@Suite("commodity alias errors") struct CommodityAliasErrorTests {
    @Test(arguments: [
        ("commodity USD 1.00  ; alias: $\n\ncommodity EUR 1.00  ; alias: $\n", 1),
        ("commodity USD 1.00  ; alias: $\ncommodity $ 1.00  ; alias: US\n", 2),
        ("; prices\ncommodity USD 1.00  ; alias:\n", 2),
        ("commodity 1.00 hrs\n  ; alias: 0 min\n", 1),
    ] as [(String, Int)])
    func `an alias hledger refuses is refused at its line`(text: String, line: Int) {
        #expect {
            try JournalParser().parse(text)
        } throws: { error in
            guard let error = error as? LedgerError, case .unreadableDirective = error.withoutLocation else {
                return false
            }
            return error.line == line
        }
    }

    @Test
    func `an alias refused in an included file names the file and its line`() throws {
        let files = try JournalFiles([
            "main.journal": "include part.journal\ncommodity EUR 1.00  ; alias: $\n",
            "part.journal": "\n\ncommodity USD 1.00  ; alias: $\n",
        ])
        defer { files.remove() }
        #expect {
            try files.parse("main.journal")
        } throws: { error in
            guard case let .inJournal(1, nil, .inIncludedFile(path, inner)) = error as? LedgerError else {
                return false
            }
            return path == files.url("part.journal").path && inner.line == 3
        }
    }
}
