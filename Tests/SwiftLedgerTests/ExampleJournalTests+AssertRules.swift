@testable import SwiftLedger
import Testing

/// The tests for the example's `assert` rule.
extension ExampleJournalTests {
    /// The rules are kept as the file writes them, and hold: the savings
    /// never end a day below $1000, and a salary arrives between each 15th
    /// and the next.
    @Test
    func `the example's assert rules are kept and hold`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        #expect(journal.directives.contains("assert none daily  Assets:Savings balance:<+$1000.00"))
        #expect(journal.directives.contains("assert some every 15th day to 2024-03-15  Income:Salary"))
        let today = try JournalDate(year: 2026, month: 12, day: 17)
        #expect(Ledger(journal: journal).checkAssertRules(today: today).isEmpty)
    }
}
