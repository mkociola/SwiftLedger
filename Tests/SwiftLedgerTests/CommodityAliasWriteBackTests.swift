import Foundation
@testable import SwiftLedger
import Testing

/// A posting a commodity alias converted is written back as its line wrote
/// it, price and assertion included, when its entry is rebuilt, since the
/// converted form can hold more digits than a file does and no longer reads
/// back to the same posting.
@Suite("commodity alias write-back") struct CommodityAliasWriteBackTests {
    @Test
    func `a rebuilt entry writes a converted price and assertion as the line wrote them`() throws {
        let text = """
        commodity 1.00 hrs  ; alias: 60 min

        2024-01-01 Work
            Time:Project  10 min @ $1 = 10 min
            Assets:Cash

        """
        var journal = try JournalParser().parse(text)
        let entry = try #require(journal.transactions.first)
        #expect(entry.postings[0].price == .total(Amount(quantity: 10, commodity: "$", commodityIsPrefix: true)))
        let rebuilt = try Transaction(date: entry.date, description: "Edited", postings: entry.postings)
        let replaced = journal.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        let written = JournalSerializer().serialize(journal)
        #expect(written.contains("Time:Project  10 min @ $1 = 10 min\n"))
        #expect(try JournalParser().parse(written).transactions.first?.postings == entry.postings)
    }

    @Test
    func `a rebuilt entry writes the converted amount once no alias converts what the line wrote`() throws {
        let text = """
        commodity USD 1.00  ; alias: $

        2024-01-01 Lunch
            Expenses:Food  $5
            Assets:Cash  -5 USD

        """
        var journal = try JournalParser().parse(text)
        let entry = try #require(journal.transactions.first)
        journal.items.removeFirst()
        let rebuilt = try Transaction(date: entry.date, description: "Edited", postings: entry.postings)
        let replaced = journal.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        let written = JournalSerializer().serialize(journal)
        #expect(!written.contains("$"))
        let reread = try #require(try JournalParser().parse(written).transactions.first)
        #expect(reread.postings.map(\.amount) == entry.postings.map(\.amount))
    }

    @Test
    func `an entry built from amounts a unit alias divided balances to a minute`() throws {
        let text = """
        commodity 1.00 hrs  ; alias: 60 min

        2024-01-01 Work
            Time:Project  10 min
            Time:Other  -5 min
            Time:Rest  -5 min

        """
        let entry = try #require(try JournalParser().parse(text).transactions.first)
        let date = entry.date
        #expect(throws: LedgerError.self) {
            try Transaction(date: date, description: "Off by five minutes", postings: Array(entry.postings.prefix(2)))
        }
        #expect(throws: Never.self) {
            try Transaction(date: date, description: "Whole", postings: entry.postings)
        }
    }
}
