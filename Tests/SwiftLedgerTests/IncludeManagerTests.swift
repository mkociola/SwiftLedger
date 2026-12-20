import Foundation
@testable import SwiftLedger
import Testing

/// A directive edit makes `LedgerManager` re-read the journal as the saved
/// files read it. For a journal read from a file that means re-reading every
/// file it includes, following an `include` line just added, and handing each
/// file's entries back the ids they had, so a value the caller holds still
/// finds its entry (issue #45).
@Suite("the manager re-reads every included file after a directive edit") struct IncludeManagerTests {
    static let part = IncludeEditTests.part

    static func manager(_ files: JournalFiles) throws -> LedgerManager {
        try LedgerManager(store: PlainTextJournalStore(url: files.url("top.journal")))
    }

    static func entry(_ description: String) -> String {
        "2024-01-0\(description.count % 9 + 1) \(description)\n    Expenses:Rent  $1.00\n    Assets:Checking\n"
    }

    @Test
    func `adding an include line follows it`() throws {
        let files = try JournalFiles(["top.journal": Self.entry("Rent"), "part.journal": Self.part])
        defer { files.remove() }
        let manager = try Self.manager(files)
        try manager.add(.directive("include part.journal"))
        #expect(manager.currentJournal.transactions.map(\.description) == ["Rent", "Opening balance", "Salary"])
        #expect(manager.currentJournal.items.contains { if case .include = $0 { true } else { false } })
        #expect(try files.read("top.journal").hasSuffix("\ninclude part.journal\n"))
    }

    @Test
    func `removing a directive line rebooks entries in included files`() throws {
        let files = try JournalFiles([
            "top.journal": "apply account Top\ninclude part.journal\n",
            "part.journal": "2024-01-01 In\n    a  $1.00\n    b\n",
        ])
        defer { files.remove() }
        let manager = try Self.manager(files)
        #expect(manager.currentJournal.transactions.first?.postings.first?.accountName == "Top:a")
        try manager.remove(.directive("apply account Top"))
        #expect(manager.currentJournal.transactions.first?.postings.first?.accountName == "a")
    }

    /// The re-read journal is what is saved, so it carries the edit marks
    /// of the files it was read from: a parse marks none, and the store
    /// writes only the files that are marked.
    @Test
    func `a directive edited in an included file is written to it`() throws {
        let files = try JournalFiles([
            "top.journal": "include part.journal\n",
            "part.journal": "P 2024-01-01 EUR $1.10\n\n2024-01-01 In\n    a  $1.00\n    b\n",
        ])
        defer { files.remove() }
        let manager = try Self.manager(files)
        #expect(try manager.replace(.directive("P 2024-01-01 EUR $1.10"), with: .directive("P 2024-01-01 EUR $1.20")))
        #expect(try files.read("part.journal").hasPrefix("P 2024-01-01 EUR $1.20\n"))
    }

    @Test
    func `ids survive a reload per file`() throws {
        let files = try JournalFiles([
            "top.journal": "; the parts\ninclude part.journal\n\n" + Self.entry("Rent"),
            "part.journal": Self.part,
            "second.journal": Self.entry("Second"),
        ])
        defer { files.remove() }
        let manager = try Self.manager(files)
        let salary = try #require(manager.currentJournal.transactions.first { $0.description == "Salary" })
        let rent = try #require(manager.currentJournal.transactions.first { $0.description == "Rent" })
        // An include line read ahead of every other entry: carried over by
        // position, each id would land on the entry before it.
        let second = JournalItem.include(IncludedFiles(line: "include second.journal", journals: []))
        try manager.replace(.comment("; the parts"), with: second)
        let order = manager.currentJournal.transactions.map(\.description)
        #expect(order == ["Second", "Opening balance", "Salary", "Rent"])
        let pay = try IncludeEditTests.rebuilt(salary, as: "Pay")
        let lease = try IncludeEditTests.rebuilt(rent, as: "Lease")
        #expect(try manager.replace(.transaction(salary), with: .transaction(pay)))
        #expect(try manager.replace(.transaction(rent), with: .transaction(lease)))
        #expect(try files.read("part.journal").contains("Pay"))
        #expect(try files.read("top.journal").contains("Lease"))
    }

    @Test
    func `removing an include line drops its entries and keeps other ids`() throws {
        let files = try JournalFiles([
            "top.journal": "include a.journal\ninclude b.journal\n\n" + Self.entry("Rent"),
            "a.journal": Self.entry("A"),
            "b.journal": Self.entry("B"),
        ])
        defer { files.remove() }
        let manager = try Self.manager(files)
        let journal = manager.currentJournal
        let first = try #require(journal.items.first)
        let held = journal.transactions.filter { $0.description != "A" }
        try manager.remove(first)
        #expect(manager.currentJournal.transactions.map(\.description) == ["B", "Rent"])
        #expect(manager.currentJournal.transactions == held)
        #expect(try files.read("top.journal").hasPrefix("include b.journal\n"))
    }

    @Test
    func `a transaction built in code is written in either file at the digits it balances at`() throws {
        let files = try JournalFiles([
            "top.journal": "include part.journal\n\n2024-01-05 Rent\n    Expenses:Rent  €12.00\n    Assets:Checking\n",
            "part.journal": "2024-01-01 Opening\n    Assets:Checking  €10\n    Equity:Opening\n",
        ])
        defer { files.remove() }
        let manager = try Self.manager(files)
        let opening = try #require(manager.currentJournal.transactions.first)
        // 3 × €3.33 is €9.99: within half a euro, which is all the part's
        // whole-euro amounts claim, and off by a cent at the top file's two
        // places, so the top file writes it in whole euros too.
        let euros = { Amount(quantity: $0, commodity: "€", commodityIsPrefix: true) }
        let bought = try Transaction(date: opening.date, description: "Bought", postings: [
            Posting(
                accountName: "Assets:Broker",
                amount: Amount(quantity: 3, commodity: "AAPL"),
                price: .perUnit(euros(#require(Decimal(string: "3.33")))),
            ),
            Posting(accountName: "Assets:Checking", amount: euros(-10)),
        ])
        #expect(manager.balance(of: bought.postings, replacing: .transaction(opening)).real == .balanced)
        #expect(manager.balance(of: bought.postings).real == .balanced)
        #expect(try manager.replace(.transaction(opening), with: .transaction(bought)))
        try manager.add(.transaction(bought))
        #expect(try files.read("top.journal").hasSuffix("  -€10\n"))
        #expect(throws: Never.self) { try files.parse("top.journal") }
    }

    @Test
    func `a hand-built include item is read from disk`() throws {
        let files = try JournalFiles(["top.journal": Self.entry("Rent"), "part.journal": Self.part])
        defer { files.remove() }
        let manager = try Self.manager(files)
        try manager.add(.include(IncludedFiles(line: "include part.journal", journals: [])))
        #expect(manager.currentJournal.transactions.map(\.description) == ["Rent", "Opening balance", "Salary"])
    }

    @Test
    func `a hand-built include line holding a line break is refused`() throws {
        let files = try JournalFiles(["top.journal": Self.entry("Rent"), "part.journal": Self.part])
        defer { files.remove() }
        let manager = try Self.manager(files)
        let line = "include part.journal\n" + Self.entry("Smuggled")
        #expect(throws: LedgerError.lineBreakInField("directive")) {
            try manager.add(.include(IncludedFiles(line: line, journals: [])))
        }
        #expect(try files.read("top.journal") == Self.entry("Rent"))
    }

    /// A journal decoded from JSON names no file, so its `include` lines
    /// cannot be followed again: an edit keeps the included entries it holds
    /// and is not held to a reading without them.
    @Test
    func `a journal from no file keeps its included entries through an edit`() throws {
        let files = try JournalFiles([
            "top.journal": "include part.journal\n" + Self.entry("Rent"), "part.journal": Self.entry("Inner"),
        ])
        defer { files.remove() }
        let read = try JournalParser().parse(fileAt: files.url("top.journal"))
        let journal = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(read))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: Ledger(journal: journal)))
        try manager.add(.accountDirective(AccountDirective(name: "Assets:New")))
        #expect(manager.currentJournal.transactions.map(\.description) == ["Inner", "Rent"])
        let inner = try #require(manager.currentJournal.transactions.first)
        let edited = try Transaction(date: inner.date, description: "Edited", postings: inner.postings)
        #expect(try manager.replace(.transaction(inner), with: .transaction(edited)))
        #expect(manager.currentJournal.transactions.map(\.description) == ["Edited", "Rent"])
    }

    /// An edit that changes how the included entries read cannot be checked
    /// against a reading of a journal from no file, so it is refused rather
    /// than leave them booked as they were while the saved text says
    /// otherwise.
    @Test
    func `a journal from no file refuses an edit that rebooks its included entries`() throws {
        let files = try JournalFiles([
            "top.journal": "apply account Top\ninclude part.journal\n",
            "part.journal": "2024-01-01 In\n    a  $1.00\n    b\n",
        ])
        defer { files.remove() }
        let read = try JournalParser().parse(fileAt: files.url("top.journal"))
        let journal = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(read))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: Ledger(journal: journal)))
        let reason = "The journal names no file, so the line cannot be followed to read the edit"
        #expect(throws: LedgerError.unreadableInclude("part.journal", reason: reason)) {
            try manager.remove(.directive("apply account Top"))
        }
        #expect(manager.currentJournal == journal)
    }
}
