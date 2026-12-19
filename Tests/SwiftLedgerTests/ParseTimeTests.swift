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
}
