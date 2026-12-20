@testable import SwiftLedger
import Testing

/// The tests for the example's entry balanced at the digits it writes. Each
/// topic of the example keeps its tests in a file of its own, so that changes
/// made side by side add to different files rather than all growing one past
/// the length SwiftLint allows.
extension ExampleJournalTests {
    /// The euro coin balances at whole dollars, and a rebuilt copy is written
    /// at them rather than at the cents the file writes dollars in.
    @Test
    func `the example's entry balanced at its own digits is rebuilt at them`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let entry = try #require(journal.transactions.first { $0.description == "Euro coin from a market stall" })
        #expect(journal.commodityFormats["$"]?.fractionDigits == 2)
        let rebuilt = try Transaction(date: entry.date, description: "Euro coin, rebuilt", postings: entry.postings)
        let replaced = journal.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        let text = JournalSerializer().serialize(journal)
        #expect(text.contains("€1 @ $1.4\n"))
        #expect(text.contains(" -$1\n"))
        #expect(try JournalParser().parse(text).transactions.count == journal.transactions.count)
    }
}
