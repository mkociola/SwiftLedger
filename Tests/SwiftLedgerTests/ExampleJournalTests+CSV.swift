import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's include of CSV data.
extension ExampleJournalTests {
    /// Opened from its file, the example reads the card payments out of
    /// `sample-card.csv` by its rules, books the bakery's as a grocery, reads
    /// the tram fare's `($-2.50)` and the refund's `--4.00` as hledger 2.0
    /// reads them, and holds them read only: the manager refuses to change one, and the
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
        let fare = try #require(journal.transactions.first { $0.description == "Tram fare" })
        #expect(try fare.postings.first?.amount
            == Amount(quantity: #require(Decimal(string: "-2.50")), commodity: "$", commodityIsPrefix: true))
        let refund = try #require(journal.transactions.first { $0.description == "Parking refund" })
        #expect(try refund.postings.first?.amount
            == Amount(quantity: #require(Decimal(string: "4.00")), commodity: "$", commodityIsPrefix: true))
        #expect(journal.isGenerated(.transaction(bakery)))
        let files = JournalSerializer().serializedFiles(journal)
        #expect(files.map { $0.file?.lastPathComponent } == ["sample.ledger", "sample-include.ledger"])
        #expect(try files.first?.text == Self.exampleText)
    }

    /// A `(virtual)` account1 takes the museum pass's whole amount, and
    /// account2 balances the real postings, which leaves it nothing.
    @Test
    func `the example's CSV row with a virtual account1 gets no counterpart amount`() throws {
        let journal = try JournalParser().parse(fileAt: Self.exampleURL)
        let pass = try #require(journal.transactions.first { $0.description == "Museum pass from the culture budget" })
        #expect(pass.postings.map(\.accountName) == ["Budget:Culture", "Expenses:Culture"])
        #expect(pass.postings.map(\.kind) == [.virtual, .real])
        #expect(pass.postings.map(\.amount.quantity) == [-12, 0])
    }

    /// The hotel row's currency sample writes a decimal comma, so its
    /// `-1.250` is read as hledger 2.0 reads it, as twelve hundred and fifty
    /// euros.
    @Test
    func `the example's CSV currency sample decides the decimal mark`() throws {
        let journal = try JournalParser().parse(fileAt: Self.exampleURL)
        let hotel = try #require(journal.transactions.first { $0.description == "Hotel in Lyon" })
        #expect(hotel.postings.map(\.amount) == [
            Amount(quantity: -1250, commodity: "EUR"), Amount(quantity: 1250, commodity: "EUR"),
        ])
    }

    /// The taxi row books `10/3` beside a balance assignment of `-3.33`,
    /// which writes the only places in the entry, so the third is rounded to
    /// `$3.33`, as hledger 2.0 rounds it, and the entry balances.
    @Test
    func `the example's CSV row with an expression rounds it to the assignment's places`() throws {
        let journal = try JournalParser().parse(fileAt: Self.exampleURL)
        let taxi = try #require(journal.transactions.first { $0.description == "Taxi Sam paid" })
        #expect(taxi.postings.map(\.accountName) == ["Expenses:Transport", "Liabilities:Sam"])
        #expect(try taxi.postings.map(\.amount.quantity) == [
            #require(Decimal(string: "3.33")), #require(Decimal(string: "-3.33")),
        ])
    }
}
