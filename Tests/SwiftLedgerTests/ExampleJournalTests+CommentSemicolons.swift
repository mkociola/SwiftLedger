@testable import SwiftLedger
import Testing

/// The tests for the example's semicolon inside a comment.
extension ExampleJournalTests {
    /// The jar's `;type: A` is a tag named `;type`, so the jar is typed by
    /// its name, as hledger 2.0 types it.
    @Test
    func `the example's jar declares no type behind a semicolon`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        #expect(ledger.journal.accountDirective(named: "Expenses:Jar")?.type == nil)
        #expect(ledger.detailedType(of: "Expenses:Jar") == .expense)
    }
}
