import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's amounts written as sums. Each topic of the
/// example keeps its tests in a file of its own, so that changes made side by
/// side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// Each share of the dinner is rounded to the cents the entry writes,
    /// the elided line takes the cent left over, and clearing the entry
    /// keeps the calculation on each line.
    @Test
    func `the example's dinner split is worked out to the cent`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let dinner = try #require(journal.transactions.first { $0.description == "Dinner split three ways" })
        let shares = dinner.postings.map(\.amount.quantity)
        #expect(shares == [-107, Decimal(string: "35.67"), Decimal(string: "35.67"), Decimal(string: "35.66")])
        let rebuilt = try Transaction(
            date: dinner.date, status: .cleared, description: dinner.description, postings: dinner.postings,
        )
        let replaced = journal.replace(.transaction(dinner), with: .transaction(rebuilt))
        #expect(replaced)
        let text = JournalSerializer().serialize(journal)
        #expect(text.contains("2024-03-03 * Dinner split three ways\n"))
        #expect(text.contains("    Assets:Receivable:Sam      ($92.00 + $15.00) / 3\n"))
        #expect(text.contains("    Assets:Receivable:Kim      ($92.00 + $15.00) / 3\n"))
        let reread = try JournalParser().parse(text)
        #expect(reread.transactions.first { $0.description == dinner.description }?.postings == dinner.postings)
    }

    @Test
    func `changing the farm stand payee keeps the multiplication`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let market = try #require(journal.transactions.first { $0.description == "Farm stand" })
        #expect(market.postings.map(\.amount.quantity) == [25, -25])
        let renamed = try Transaction(date: market.date, description: "Groceries", postings: market.postings)
        let replaced = journal.replace(.transaction(market), with: .transaction(renamed))
        #expect(replaced)
        let text = JournalSerializer().serialize(journal)
        #expect(text.contains("2024-03-04 Groceries\n    Expenses:Food          $12.50 * 2\n"))
    }
}
