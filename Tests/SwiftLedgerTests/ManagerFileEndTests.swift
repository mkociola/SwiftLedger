import Foundation
@testable import SwiftLedger
import Testing

/// What `LedgerManager` saves keeps the bytes the user did not edit and
/// loads back, as hledger 2.0 reads it.
@Suite("the manager saves a file that loads") struct ManagerFileEndTests {
    /// An entry appended to a file ending in a newline leaves it ending in
    /// one, so text appended after it starts on a line of its own, and
    /// removing it gives the file back.
    @Test
    func `an appended entry keeps the final newline`() throws {
        let text = "2024-01-01 a\n    x  $1\n    y  $-1\n"
        let manager = try ManagerRereadTests.manager(text)
        let entry = try ManagerRereadTests.entry("assets:new", "equity:new")
        try manager.add(.transaction(entry))
        #expect(JournalSerializer().serialize(manager.currentJournal).hasSuffix("$-7\n"))
        #expect(try manager.remove(.transaction(entry)))
        #expect(JournalSerializer().serialize(manager.currentJournal) == text)
    }

    /// Removing the declaration a lot sale is balanced by leaves a file
    /// hledger refuses, so the removal is refused and nothing changes.
    @Test
    func `removing a declaration the balancing needs is refused`() throws {
        let text = """
        commodity ABC  ; lots:
        account equity:pnl  ; type: G

        2026-01-10 buy
            assets:a   10 ABC @ $50
            assets:cash

        2026-02-01 sell
            assets:a   -5 ABC @ $70
            assets:cash   $350
            equity:pnl   $-100

        """
        let manager = try ManagerRereadTests.manager(text)
        #expect(throws: LedgerError.self) { try manager.removeAccountDirective(named: "equity:pnl") }
        #expect(JournalSerializer().serialize(manager.currentJournal) == text)
    }
}
