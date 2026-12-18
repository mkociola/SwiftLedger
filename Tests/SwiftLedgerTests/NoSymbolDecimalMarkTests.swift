import Foundation
@testable import SwiftLedger
import Testing

/// hledger reads a number with no commodity symbol by the decimal mark a
/// `commodity` directive declares for such numbers, `commodity 1,000.00`,
/// and SwiftLedger writes a rebuilt one with that mark, so that it reads
/// back the same in both.
@Suite("decimal mark of numbers with no symbol") struct NoSymbolDecimalMarkTests {
    /// A `commodity` directive for numbers with no symbol declares their
    /// mark, for reading and for writing: a renamed entry under `commodity
    /// 1.000,00` writes its thousand so that it reads back as a thousand,
    /// here and in hledger, not `1.00`.
    @Test
    func `a number with no symbol is written with the mark its directive declares`() throws {
        var journal = try JournalParser().parse("""
        commodity 1.000,00

        2024-01-01 rent
            d    1.000
            e
        """)
        let rent = try #require(journal.transactions.first)
        #expect(rent.postings.map(\.amount.quantity) == [1000, -1000])
        let renamed = try Transaction(id: rent.id, date: rent.date, description: "rent", postings: rent.postings)
        let replaced = journal.replace(.transaction(rent), with: .transaction(renamed))
        #expect(replaced)
        let reparsed = try #require(JournalParser().parse(JournalSerializer().serialize(journal)).transactions.first)
        #expect(reparsed.postings.map(\.amount.quantity) == [1000, -1000])
    }
}
