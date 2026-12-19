import Foundation
@testable import SwiftLedger
import Testing

/// A `commodity` line with no symbol below a `D` line changes no decimal
/// mark, as hledger 2.0 reads it, so an entry built in code is written by
/// the default commodity's mark and reads back as it was built.
@Suite("a no-symbol commodity line below D") struct DefaultCommodityMarkTests {
    @Test
    func `an appended entry is written by the default commodity's mark`() throws {
        var journal = try JournalParser().parse("D $1,00\ncommodity 1000.\n")
        let dollars = { (quantity: Decimal) in Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true) }
        let entry = try Transaction(
            date: JournalDate(year: 2024, month: 1, day: 2), description: "x",
            postings: [
                Posting(accountName: "d", amount: dollars(12.5)), Posting(accountName: "e", amount: dollars(-12.5)),
            ],
        )
        journal.append(.transaction(entry))
        let written = JournalSerializer().serialize(journal)
        #expect(written.contains("$12,5"))
        let reread = try JournalParser().parse(written)
        #expect(reread.transactions.first?.postings.map(\.amount) == entry.postings.map(\.amount))
    }
}
