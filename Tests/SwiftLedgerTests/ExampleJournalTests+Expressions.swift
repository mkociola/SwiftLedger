import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's amounts written as sums. Each topic of the
/// example keeps its tests in a file of its own, so that changes made side by
/// side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// Each share of the dinner is rounded to the cents the entry writes,
    /// the elided line takes the cent left over, and a rebuilt copy writes
    /// the results rather than the arithmetic.
    @Test
    func `the example's dinner split is worked out to the cent`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let dinner = try #require(journal.transactions.first { $0.description == "Dinner split three ways" })
        let shares = dinner.postings.map(\.amount.quantity)
        #expect(shares == [-107, Decimal(string: "35.67"), Decimal(string: "35.67"), Decimal(string: "35.66")])
        let rebuilt = try Transaction(date: dinner.date, description: dinner.description, postings: dinner.postings)
        let replaced = journal.replace(.transaction(dinner), with: .transaction(rebuilt))
        #expect(replaced)
        let text = JournalSerializer().serialize(journal)
        #expect(text.contains("Assets:Receivable:Sam  $35.67\n"))
        #expect(!text.contains("($92.00"))
        let reread = try JournalParser().parse(text)
        #expect(reread.transactions.first { $0.description == dinner.description }?.postings == dinner.postings)
    }
}
