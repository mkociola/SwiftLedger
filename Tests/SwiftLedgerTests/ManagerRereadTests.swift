import Foundation
@testable import SwiftLedger
import Testing

/// `LedgerManager` reads the journal it is about to save, so that the ledger
/// in memory is what the next load, and hledger, read from the file: an
/// entry written where an `alias` or `apply account` line would book it
/// under another name, or a `Y` line date it in another year, is refused,
/// and an edit above a balance assignment changes what the assignment posts.
@Suite("the manager reads back what it writes") struct ManagerRereadTests {
    static func manager(_ text: String) throws -> LedgerManager {
        try LedgerManager(store: InMemoryLedgerStore(ledger: Ledger(journal: JournalParser().parse(text))))
    }

    static func entry(_ debit: String, _ credit: String) throws -> Transaction {
        let dollars = { Amount(quantity: $0, commodity: "$", commodityIsPrefix: true) }
        return try Transaction(date: JournalDate(year: 2024, month: 6, day: 1), description: "added", postings: [
            Posting(accountName: debit, amount: dollars(7)),
            Posting(accountName: credit, amount: dollars(-7)),
        ])
    }

    static func refusesAsReadDifferently(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            return false
        } catch {
            guard case .entryReadsDifferently = error as? LedgerError else { return false }
            return true
        }
    }

    /// A file ending inside an `apply account` block, or under an alias,
    /// would book a new entry's accounts under other names than it holds.
    @Test(arguments: ["apply account top\n", "alias assets = other\n"])
    func `an entry the directives at the end would rebook is refused`(directive: String) throws {
        let text = "2024-01-01 x\n    a  $1\n    b\n\n" + directive
        let manager = try Self.manager(text)
        #expect(Self.refusesAsReadDifferently { try manager.add(.transaction(Self.entry("assets:new", "equity:new"))) })
        #expect(JournalSerializer().serialize(manager.currentJournal) == text)
    }

    /// Named as the block books it, the entry is written and reads back.
    @Test
    func `an entry named as the block books it is written`() throws {
        let manager = try Self.manager("2024-01-01 x\n    a  $1\n    b\n\napply account top\n")
        try manager.add(.transaction(Self.entry("top:assets:new", "top:equity:new")))
        let seven = Amount(quantity: 7, commodity: "$", commodityIsPrefix: true)
        #expect(manager.balance(for: "top:assets:new") == [seven])
    }

    /// An entry put back after a removal replays its own lines, which read
    /// otherwise past a `Y` line or an `apply account` block.
    @Test(arguments: [
        "apply account top\n01-31 x\n    a  $1\n    b\nend apply account\n",
        "Y 2023\n01-31 x\n    a  $1\n    b\nY 2024\n",
    ])
    func `an entry put back where it reads otherwise is refused`(text: String) throws {
        let manager = try Self.manager(text)
        let entry = try #require(manager.currentJournal.transactions.first)
        #expect(try manager.remove(.transaction(entry)))
        #expect(Self.refusesAsReadDifferently { try manager.add(.transaction(entry)) })
    }

    /// An entry put back under a `decimal-mark` line that refuses its
    /// amounts is refused with the parser's error, and nothing is written.
    @Test
    func `an entry put back where its amounts cannot be read is refused`() throws {
        let manager = try Self.manager(
            "2024-01-01 Rent\n    Expenses:Rent  1,500.00 EUR\n    Assets:Checking\n\ndecimal-mark ,\n",
        )
        let entry = try #require(manager.currentJournal.transactions.first)
        #expect(try manager.remove(.transaction(entry)))
        #expect(throws: LedgerError.self) { try manager.add(.transaction(entry)) }
        #expect(manager.currentJournal.transactions.isEmpty)
    }

    /// Changing the opening balance changes what the statement's assignment
    /// posts, as the saved file reads it, and a store that keeps the ledger
    /// it is handed, rather than its text, keeps that reading too.
    @Test
    func `an edit above a balance assignment changes what it posts`() throws {
        let manager = try Self.manager("""
        2024-01-01 Opening
            Assets:Checking    $10
            Equity:Opening

        2024-01-05 Statement
            Assets:Checking    = $15
            Income:Salary

        """)
        let opening = try #require(manager.currentJournal.transactions.first)
        let dollars = { Amount(quantity: $0, commodity: "$", commodityIsPrefix: true) }
        let changed = try Transaction(id: opening.id, date: opening.date, description: "Opening", postings: [
            Posting(accountName: "Assets:Checking", amount: dollars(11)),
            Posting(accountName: "Equity:Opening", amount: dollars(-11)),
        ])
        #expect(try manager.replace(.transaction(opening), with: .transaction(changed)))
        #expect(manager.balance(for: "Income:Salary") == [dollars(-4)])
        #expect(manager.balance(for: "Assets:Checking") == [dollars(15)])
        try manager.reload()
        #expect(manager.balance(for: "Income:Salary") == [dollars(-4)])
        #expect(manager.balance(for: "Assets:Checking") == [dollars(15)])
    }
}
