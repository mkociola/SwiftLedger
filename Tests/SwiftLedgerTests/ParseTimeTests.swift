import Foundation
@testable import SwiftLedger
import Testing

/// Reading a journal takes a time in proportion to its length, whatever
/// shape its lines have. Each journal here took minutes while a step of the
/// parser looked back over the entry or the block for every line of it, and
/// takes a second or two read once through.
@Suite("the parser reads long entries and blocks once through") struct ParseTimeTests {
    @Test(.timeLimit(.minutes(1)))
    func `an entry of many postings`() throws {
        let postings = (0 ..< 20000).map { "    a:\($0)  $1\n" }.joined()
        let journal = try JournalParser().parse("2024-01-01 opening\n" + postings + "    equity\n")
        #expect(journal.transactions.first?.postings.count == 20001)
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["    ; note\n", "    foo bar\n"])
    func `a block of many indented lines`(line: String) throws {
        let text = "account a\n" + String(repeating: line, count: 60000)
        #expect(try JournalParser().parse(text).items.count == 60002)
        #expect(try JournalSerializer().serialize(JournalParser().parse(text)) == text)
    }

    /// The block an indented line belongs to is the one the walk up from
    /// it finds, read forward: an empty line ends every block, and a line
    /// of nothing but spaces ends a rule's and not a declaration's.
    @Test
    func `an indented line still finds the block it belongs to`() throws {
        let parser = JournalParser()
        #expect(throws: Never.self) { try parser.parse("account a\n    ; x\n  \n    note y\n") }
        #expect(throws: LedgerError.self) { try parser.parse("account a\n    ; x\n\n    note y\n") }
        #expect(throws: LedgerError.self) { try parser.parse("= expenses\n    a  1\n  \n    b  1\n") }
        #expect(throws: LedgerError.self) { try parser.parse("= expenses\n    a  $1\n    ; date:01-05\n") }
    }
}
