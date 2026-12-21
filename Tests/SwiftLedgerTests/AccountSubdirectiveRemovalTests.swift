import Foundation
@testable import SwiftLedger
import Testing

/// The indented lines under an `account` directive are its subdirectives,
/// kept as `.directive` items of their own, and removing the directive used
/// to leave them where they stood: under the previous directive, where
/// hledger and the parser refuse the file, or under an entry's postings,
/// where the next parse booked them as a posting (issue #117). Removing the
/// directive takes them with it now, by name or by value, and a blank line
/// ends what goes.
@Suite("removing an account directive with subdirectives") struct AccountSubdirectiveRemovalTests {
    static let text = "account Assets:Checking\n    note current account\n\n"
        + "account Assets:Savings\n    note savings\n    ; for the statement\n    \n    type Asset\n\n"
        + "2024-01-01 Salary\n    Assets:Checking  $1.00\n    Income:Salary\n"

    /// What the file holds once the savings declaration is gone: its `note`,
    /// the comment, the line of nothing but spaces and its `type` with it, the checking
    /// declaration's own note and the entry untouched, and a file the parser
    /// loads again.
    static let without = "account Assets:Checking\n    note current account\n\n\n"
        + "2024-01-01 Salary\n    Assets:Checking  $1.00\n    Income:Salary\n"

    @Test
    func `removing by name takes the subdirectives with it`() throws {
        var journal = try JournalParser().parse(Self.text)
        let removed = journal.removeAccountDirective(named: "Assets:Savings")
        #expect(removed?.name == "Assets:Savings")
        let written = JournalSerializer().serialize(journal)
        #expect(written == Self.without)
        #expect(try JournalParser().parse(written).transactions.count == 1)
    }

    @Test
    func `removing by value takes the subdirectives with it`() throws {
        var journal = try JournalParser().parse(Self.text)
        let removed = try journal.remove(.accountDirective(AccountDirective(name: "Assets:Savings")))
        #expect(removed)
        #expect(JournalSerializer().serialize(journal) == Self.without)
    }

    /// A block that ends the file, with no line ending after it, so appending
    /// it puts it back where it was.
    static let last = "account Assets:Checking\n    note current account\n\n"
        + "account Assets:Savings  ; type: A\n    note savings\n    ; for the statement"

    @Test
    func `the directive removed by name carries its subdirectives back`() throws {
        var journal = try JournalParser().parse(Self.last)
        let taken = journal.removeAccountDirective(named: "Assets:Savings")
        let removed = try #require(taken)
        #expect(JournalSerializer().serialize(journal) == "account Assets:Checking\n    note current account\n")
        journal.append(.accountDirective(removed))
        #expect(JournalSerializer().serialize(journal) == Self.last)
    }

    @Test
    func `the directive looked up by name carries its subdirectives`() throws {
        var journal = try JournalParser().parse(Self.last)
        let declared = try #require(journal.accountDirective(named: "Assets:Savings"))
        journal.removeAccountDirective(named: "Assets:Savings")
        journal.append(.accountDirective(declared))
        #expect(JournalSerializer().serialize(journal) == Self.last)
    }

    @Test
    func `a renamed directive keeps its comment and subdirectives`() throws {
        var journal = try JournalParser().parse(Self.last)
        let taken = journal.removeAccountDirective(named: "Assets:Savings")
        let removed = try #require(taken)
        let renamed = try removed.renamed(to: "Assets:Reserve")
        #expect(renamed.type == .asset)
        journal.append(.accountDirective(renamed))
        #expect(JournalSerializer().serialize(journal)
            == Self.last.replacingOccurrences(of: "Assets:Savings", with: "Assets:Reserve"))
    }

    /// Through the manager, which reads the file back after each save, the
    /// block comes back whole at the end of the file.
    @Test
    func `a manager removal and add give the block back`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.last))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let removed = try #require(try manager.removeAccountDirective(named: "Assets:Savings"))
        try manager.add(.accountDirective(removed))
        #expect(JournalSerializer().serialize(manager.currentJournal)
            .hasSuffix("account Assets:Savings  ; type: A\n    note savings\n    ; for the statement\n"))
    }
}
