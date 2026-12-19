import Foundation
@testable import SwiftLedger
import Testing

/// An entry nobody touched writes its expressions back as the file wrote
/// them. One rebuilt writes what they came to, as `hledger print` does, in a
/// form that reads back as the same numbers.
@Suite("amount expressions written back") struct AmountExpressionWritingTests {
    static let journal = """
    2026-01-01 dinner split three ways
        liabilities:card         $-107.00
        assets:receivable:ana    ($92.00 + $15.00) / 3
        assets:receivable:raj    ($92.00 + $15.00) / 3
        expenses:food

    2026-01-02 pounds
        assets:gbp    1 GBP @ (1 / 1.14 EUR)
        assets:eur

    """

    @Test
    func `an untouched entry writes its expressions back`() throws {
        let journal = try JournalParser().parse(Self.journal)
        #expect(JournalSerializer().serialize(journal) == Self.journal)
        let split = try #require(journal.transactions.first)
        #expect(split.postings[1].amount.quantity == Decimal(string: "35.67"))
    }

    @Test
    func `a rebuilt entry writes the results and reads them back`() throws {
        var journal = try JournalParser().parse(Self.journal)
        for old in journal.transactions {
            let rebuilt = try Transaction(
                id: old.id, date: old.date, description: old.description, postings: old.postings,
            )
            let replaced = journal.replace(.transaction(old), with: .transaction(rebuilt))
            #expect(replaced)
        }
        let text = JournalSerializer().serialize(journal)
        #expect(!text.contains("/"))
        #expect(text.contains("$35.67"))
        let reread = try JournalParser().parse(text)
        #expect(reread.transactions.map(\.postings) == journal.transactions.map(\.postings))
    }
}
