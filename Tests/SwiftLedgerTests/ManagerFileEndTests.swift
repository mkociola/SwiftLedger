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

    /// An entry put back at the end of a file lands under the last entry's
    /// postings, so an indented comment line it carries is written flush
    /// left: indented, it would be that posting's comment, and its `date:`
    /// tag the posting's date.
    @Test
    func `an indented comment of an appended entry stays out of the posting above`() throws {
        let manager = try ManagerRereadTests.manager(
            "\n  ; note date:2024-05-05\n2024-01-02 b\n    x  $2\n    y\n2024-01-01 a\n    x  $1\n    y\n",
        )
        let entry = try #require(manager.currentJournal.transactions.first)
        #expect(try manager.remove(.transaction(entry)))
        try manager.add(.transaction(entry))
        let text = JournalSerializer().serialize(manager.currentJournal)
        #expect(text.hasSuffix("    y\n; note date:2024-05-05\n2024-01-02 b\n    x  $2\n    y\n"))
        #expect(manager.currentJournal.transactions.first?.postings.allSatisfy { $0.date == nil } == true)
    }

    /// A file that ends in comment lines keeps them when an entry added
    /// after them is removed again, in the same session or after a reload:
    /// the entry is written below the final newline, not directly under
    /// them, where they would be read as its own.
    @Test
    func `an appended entry does not take the comment lines the file ends with`() throws {
        let text = "2024-01-01 a\n    x  $1\n    y  $-1\n\n; TODO: reconcile March\n"
        let manager = try ManagerRereadTests.manager(text)
        try manager.add(.transaction(ManagerRereadTests.entry("assets:new", "equity:new")))
        let saved = JournalSerializer().serialize(manager.currentJournal)
        let reloaded = try ManagerRereadTests.manager(saved)
        let entry = try #require(reloaded.currentJournal.transactions.last)
        #expect(entry.precedingComments.isEmpty)
        #expect(try reloaded.remove(.transaction(entry)))
        #expect(JournalSerializer().serialize(reloaded.currentJournal) == text)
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
