import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's include of CSV data.
extension ExampleJournalTests {
    /// Opened from its file, the example reads the two card payments out of
    /// `sample-card.csv` by its rules, books the bakery's as a grocery, and
    /// holds them read only: the manager refuses to change one, and the
    /// serializer writes the example and its journal part, never the CSV.
    @Test
    func `the example's CSV include reads the card payments by their rules`() throws {
        let journal = try JournalParser().parse(fileAt: Self.exampleURL)
        let bakery = try #require(journal.transactions.first { $0.description == "Corner bakery" })
        let parking = try #require(journal.transactions.first { $0.description == "City parking" })
        #expect(try bakery.date == JournalDate(year: 2024, month: 3, day: 23))
        #expect(bakery.postings.map(\.accountName) == ["Liabilities:CreditCard", "Expenses:Food:Groceries"])
        #expect(parking.postings.map(\.accountName) == ["Liabilities:CreditCard", "Expenses:Transport"])
        #expect(try bakery.postings.map(\.amount) == [
            Amount(quantity: #require(Decimal(string: "-6.20")), commodity: "$", commodityIsPrefix: true),
            Amount(quantity: #require(Decimal(string: "6.20")), commodity: "$", commodityIsPrefix: true),
        ])
        #expect(journal.isGenerated(.transaction(bakery)))
        let files = JournalSerializer().serializedFiles(journal)
        #expect(files.map { $0.file?.lastPathComponent } == ["sample.ledger", "sample-include.ledger"])
        #expect(try files.first?.text == Self.exampleText)
    }
}
