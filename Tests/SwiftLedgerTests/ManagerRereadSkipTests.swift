import Foundation
@testable import SwiftLedger
import Testing

/// `LedgerManager` reads the saved text again after an edit, so that the
/// ledger in memory is the one the file reads, and leaves the reading out
/// where it cannot differ: plain entries edited in a journal that holds
/// nothing an entry's reading depends on. Reading every file again for
/// each entry made an import of a thousand rows take minutes.
@Suite("an edit of plain entries is not read again") struct ManagerRereadSkipTests {
    static let plain = "account Assets:Bank\ncommodity $1,000.00\nP 2024-01-01 EUR $1.10\n\n"
        + "2024-01-01 Shop  ; note\n    Expenses:Food    $5.25\n    Assets:Bank\n"

    @Test
    func `a journal of plain entries reads each one alone`() throws {
        #expect(try JournalParser().parse(Self.plain).readsEntriesAlone)
        let block = "comment\nalias a = b\n\nD 1,00\nend comment\n; lots of notes\n"
        #expect(try JournalParser().parse(block + Self.plain).readsEntriesAlone)
        #expect(try !JournalParser().parse(block + "D $1.00\n" + Self.plain).readsEntriesAlone)
    }

    /// Each line or entry here changes how an entry below it, or any
    /// entry, reads, or what another entry posts once one is added.
    @Test(arguments: [
        "alias checking = Assets:Bank\n", "apply account Personal\n", "D $1,000.00\n", "Y 2024\n",
        "decimal-mark ,\n", "commodity 1.00 hrs  ; alias: 60 min\n", "commodity ABC  ; lots:\n",
        "commodity ABC\n    ; lots: FIFO\n", "account Assets:Wallet  ; alias: wallet\n",
        "account Assets:Wallet\n    ; alias: wallet\n",
        "= Expenses:Food\n    (Budget:Food)  *-1\n", "~ monthly\n    Expenses:Rent  $10\n    Assets:Bank\n",
        "2024-01-02 set\n    Assets:Bank    = $50.00\n    Equity\n",
        "2024-01-02 buy\n    Assets:Funds    1 VTI {$10.00}\n    Assets:Bank\n",
    ])
    func `a journal holding a line entries depend on does not`(lines: String) throws {
        #expect(try !JournalParser().parse(lines + "\n" + Self.plain).readsEntriesAlone)
    }

    @Test
    func `a journal that ends inside a block comment does not`() throws {
        #expect(try !JournalParser().parse(Self.plain + "\ncomment\nnotes\n").readsEntriesAlone)
    }

    /// Ten thousand entries take about a second to read, so a hundred
    /// edits that each read them again would not finish within the minute.
    @Test(.timeLimit(.minutes(1)))
    func `adding, replacing and removing entries does not read a long journal again`() throws {
        let entries = (0 ..< 10000).map { "2024-01-01 Shop \($0)\n    Expenses:Food    $5.25\n    Assets:Bank\n\n" }
        let manager = try ManagerRereadTests.manager("account Assets:Bank\n\n" + entries.joined())
        for index in 0 ..< 40 {
            var entry = try ManagerRereadTests.entry("Expenses:Food", "Assets:Bank")
            try manager.add(.transaction(entry))
            let renamed = try Transaction(
                id: entry.id, date: entry.date, description: "renamed \(index)", postings: entry.postings,
            )
            #expect(try manager.replace(.transaction(entry), with: .transaction(renamed)))
            entry = renamed
            if index.isMultiple(of: 2) { #expect(try manager.remove(.transaction(entry))) }
        }
        #expect(manager.currentJournal.transactions.count == 10020)
        #expect(manager.balance(for: "Expenses:Food").map(\.quantity) == [Decimal(string: "52640")])
        let saved = JournalSerializer().serialize(manager.currentJournal)
        #expect(try JournalParser().parse(saved).transactions.map(\.postings)
            == manager.currentJournal.transactions.map(\.postings))
    }

    /// An entry put back with the lines it was parsed from is still read
    /// where it lands: these were read under a `Y` line and name no year,
    /// so the plain journal cannot take them.
    @Test
    func `an entry that replays its lines is still read where it lands`() throws {
        let other = try JournalParser().parse("Y 2023\n\n01-05 Shop\n    Expenses:Food    $1.00\n    Assets:Bank\n")
        let entry = try #require(other.transactions.first)
        let manager = try ManagerRereadTests.manager(Self.plain)
        #expect(throws: LedgerError.self) { try manager.add(.transaction(entry)) }
        #expect(manager.currentJournal.transactions.count == 1)
    }

    /// A price built in code is given the places the file writes it with,
    /// as the next load reads it, and the edit after it is plain again.
    @Test
    func `an entry with a new price is read as the file writes it`() throws {
        let manager = try ManagerRereadTests.manager(Self.plain)
        let dollars = Amount(quantity: -11, commodity: "$", commodityIsPrefix: true)
        try manager.add(.transaction(Transaction(
            date: JournalDate(year: 2024, month: 1, day: 2), description: "fx",
            postings: [
                Posting(accountName: "Assets:Euros", amount: Amount(quantity: 10, commodity: "EUR"), price: .perUnit(
                    Amount(quantity: Decimal(string: "1.1") ?? 0, commodity: "$", commodityIsPrefix: true),
                )),
                Posting(accountName: "Assets:Bank", amount: dollars),
            ],
        )))
        let saved = JournalSerializer().serialize(manager.currentJournal)
        #expect(saved.contains("10 EUR @ $1.10\n"))
        #expect(manager.currentJournal.transactions.last?.postings.first?.priceDigits == 2)
        #expect(try JournalParser().parse(saved).transactions.map(\.postings)
            == manager.currentJournal.transactions.map(\.postings))
    }
}
