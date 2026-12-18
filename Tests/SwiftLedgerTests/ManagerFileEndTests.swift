import Foundation
@testable import SwiftLedger
import Testing

/// What `LedgerManager` saves keeps the bytes the user did not edit and
/// loads back, as hledger 2.0 reads it.
@Suite("the manager saves a file that loads") struct ManagerFileEndTests {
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
