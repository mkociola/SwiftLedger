@testable import SwiftLedger
import Testing

/// The tests for the example's cost written beside the conversion postings
/// that record it. Each topic of the example keeps its tests in a file of its
/// own, so that changes made side by side add to different files rather than
/// all growing one past the length SwiftLint allows.
extension ExampleJournalTests {
    /// The euros keep their cost, and the entry balances by the conversion
    /// postings, so each account holds what its line writes.
    @Test
    func `the example balances a cost by the conversion postings beside it`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let entry = try #require(
            journal.transactions.first { $0.description == "Euros bought with conversion postings" },
        )
        #expect(entry.postings.last?.price == .perUnit(Amount(quantity: 1.35, commodity: "$", commodityIsPrefix: true)))
        #expect(Transaction.balance(of: entry.postings, in: journal).real == .balanced)
    }
}
