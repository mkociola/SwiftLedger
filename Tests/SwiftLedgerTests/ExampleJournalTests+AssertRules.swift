@testable import SwiftLedger
import Testing

/// The tests for the example's `assert` rule.
extension ExampleJournalTests {
    /// The rule is kept as the file writes it, and holds: the savings never
    /// end a day below $1000.
    @Test
    func `the example's assert rule is kept and holds`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        #expect(journal.directives.contains("assert none daily  Assets:Savings balance:<+$1000.00"))
        let today = try JournalDate(year: 2026, month: 12, day: 17)
        #expect(Ledger(journal: journal).checkAssertRules(today: today).isEmpty)
    }
}
