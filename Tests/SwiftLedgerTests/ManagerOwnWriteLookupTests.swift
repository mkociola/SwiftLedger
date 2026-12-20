import Foundation
@testable import SwiftLedger
import Testing

/// The value handed to `add` or `replace` finds the entry that edit wrote,
/// though the manager keeps the entry as the saved file reads it, with
/// fields only the parser sets: an app's undo holds the value it handed
/// over and nothing else. A value the entry has since moved away from is
/// still not found, since that is how a caller learns someone else edited
/// it.
@Suite("the manager finds an entry by the value it was written from") struct ManagerOwnWriteLookupTests {
    static let opening = "2026-01-01 Opening\n    Assets:Checking  $5000\n    Equity:Opening\n"

    static func dollars(_ quantity: Decimal) -> Amount {
        Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true)
    }

    enum Leg: String, CaseIterable {
        case perUnit, total, costBasis
    }

    /// A purchase of `shares` at $150 each, the share leg priced or given a
    /// lot as `leg` says, built in code.
    static func purchase(
        _ leg: Leg, shares: Decimal = 10, payee: String = "Broker buy", id: UUID = UUID(),
    ) throws -> Transaction {
        let amount = Amount(quantity: shares, commodity: "AAPL", commodityIsPrefix: false)
        let bought = switch leg {
        case .perUnit: Posting(accountName: "Assets:Brokerage:AAPL", amount: amount, price: .perUnit(dollars(150)))
        case .total: Posting(accountName: "Assets:Brokerage:AAPL", amount: amount, price: .total(dollars(150 * shares)))
        case .costBasis:
            Posting(accountName: "Assets:Brokerage:AAPL", amount: amount, costBasis: CostBasis(cost: dollars(150)))
        }
        return try Transaction(id: id, date: JournalDate(year: 2026, month: 3, day: 9), description: payee, postings: [
            bought, Posting(accountName: "Assets:Checking", amount: dollars(-150 * shares)),
        ])
    }

    static func manager() throws -> LedgerManager {
        try LedgerManager(store: InMemoryLedgerStore(ledger: Ledger(journal: JournalParser().parse(opening))))
    }

    static func text(_ manager: LedgerManager) -> String {
        JournalSerializer().serialize(manager.currentJournal)
    }

    @Test(arguments: Leg.allCases)
    func `an added entry is removed by the value added`(leg: Leg) throws {
        let manager = try Self.manager()
        let entry = try Self.purchase(leg)
        try manager.add(.transaction(entry))
        #expect(try manager.remove(.transaction(entry)))
        #expect(Self.text(manager) == Self.opening)
    }

    /// Add, edit, undo the edit, undo the add: each step names the entry by
    /// the value the step before it wrote.
    @Test(arguments: Leg.allCases)
    func `an edit and its undo find the entry by the values they wrote`(leg: Leg) throws {
        let manager = try Self.manager()
        let entry = try Self.purchase(leg)
        let edited = try Self.purchase(leg, shares: 11)
        try manager.add(.transaction(entry))
        let added = Self.text(manager)
        #expect(try manager.replace(.transaction(entry), with: .transaction(edited)))
        #expect(try manager.replace(.transaction(edited), with: .transaction(entry)))
        #expect(Self.text(manager) == added)
        #expect(try manager.remove(.transaction(entry)))
        #expect(Self.text(manager) == Self.opening)
    }

    /// An app edits and deletes the copy it read, which already carries
    /// what the reading gave it, and its undo steps hold both that copy and
    /// the value it first added: every one of them finds the entry.
    @Test(arguments: Leg.allCases)
    func `an edit of the read copy and its undo leave the added value finding the entry`(leg: Leg) throws {
        let manager = try Self.manager()
        let entry = try Self.purchase(leg)
        try manager.add(.transaction(entry))
        let read = try #require(manager.currentJournal.transactions.last)
        let edited = try Self.purchase(leg, shares: 11, id: read.id)
        #expect(try manager.replace(.transaction(read), with: .transaction(edited)))
        #expect(try manager.replace(.transaction(edited), with: .transaction(read)))
        #expect(try manager.remove(.transaction(entry)))
        #expect(Self.text(manager) == Self.opening)
    }

    @Test(arguments: Leg.allCases)
    func `a deletion of the read copy and its undo leave the added value finding the entry`(leg: Leg) throws {
        let manager = try Self.manager()
        let entry = try Self.purchase(leg)
        try manager.add(.transaction(entry))
        let read = try #require(manager.currentJournal.transactions.last)
        #expect(try manager.remove(.transaction(read)))
        try manager.add(.transaction(read))
        #expect(try manager.remove(.transaction(entry)))
        #expect(Self.text(manager) == Self.opening)
    }

    /// Added twice, a value removes each copy in turn.
    @Test
    func `a value added twice is removed twice`() throws {
        let manager = try Self.manager()
        let entry = try Self.purchase(.perUnit)
        try manager.add(.transaction(entry))
        try manager.add(.transaction(entry))
        #expect(try manager.remove(.transaction(entry)))
        #expect(try manager.remove(.transaction(entry)))
        #expect(Self.text(manager) == Self.opening)
    }

    /// Two entries under one id, which the reading accepts while they book
    /// the same amounts: neither value may stand for the other.
    @Test
    func `a value never finds another entry that shares its id`() throws {
        let manager = try Self.manager()
        let first = try Self.purchase(.perUnit)
        let second = try Self.purchase(.perUnit, payee: "Second buy", id: first.id)
        try manager.add(.transaction(first))
        try manager.add(.transaction(second))
        #expect(try !manager.remove(.transaction(second)))
        #expect(manager.currentJournal.transactions.contains { $0.description == "Broker buy" && $0.id == first.id })
        #expect(manager.currentJournal.transactions.count == 3)
    }

    /// An assignment added below the opening balance posts what is left to
    /// assign; once the opening goes, it posts what it did on its own, and
    /// the value as it is now is the one found.
    @Test
    func `an entry back at the value it was handed as is found by that value`() throws {
        let manager = try Self.manager()
        let text = "2026-02-01 Statement\n    Assets:Checking  = $6000\n    Income:Interest\n"
        let statement = try #require(JournalParser().parse(text).transactions.first)
        try manager.add(.transaction(statement))
        let opening = try #require(manager.currentJournal.transactions.first)
        #expect(try manager.remove(.transaction(opening)))
        let current = try #require(manager.currentJournal.transactions.first)
        #expect(current == statement)
        #expect(try manager.remove(.transaction(current)))
    }

    /// What the manager remembers of its own writes goes with a reload.
    @Test
    func `a reload forgets the values written before it`() throws {
        let manager = try Self.manager()
        let entry = try Self.purchase(.perUnit)
        try manager.add(.transaction(entry))
        try manager.reload()
        #expect(try !manager.remove(.transaction(entry)))
    }

    /// Edited through another value, the entry no longer answers to the one
    /// it was added with, whichever value the edit went through and whether
    /// or not the edit kept its id.
    @Test(arguments: Leg.allCases, [(false, false), (false, true), (true, false), (true, true)])
    func `a value the entry was edited away from is not found`(
        leg: Leg, edit: (throughReadCopy: Bool, keepsID: Bool),
    ) throws {
        let manager = try Self.manager()
        let entry = try Self.purchase(leg)
        try manager.add(.transaction(entry))
        let current = try edit.throughReadCopy ? #require(manager.currentJournal.transactions.last) : entry
        let id = edit.keepsID ? entry.id : UUID()
        let edited = try Self.purchase(leg, payee: "Broker buy, corrected", id: id)
        #expect(try manager.replace(.transaction(current), with: .transaction(edited)))
        let after = Self.text(manager)
        #expect(try !manager.remove(.transaction(entry)))
        #expect(try !manager.replace(.transaction(entry), with: .transaction(Self.purchase(leg, shares: 12))))
        #expect(Self.text(manager) == after)
    }

    /// An entry of a file read under `apply account` carries the name the
    /// file wrote. Put back in the top file it is written under the name it
    /// is booked under, and the value put back still finds it.
    @Test
    func `an included entry put back in the top file is removed by the value put back`() throws {
        let top = "apply account Business\ninclude part.journal\nend apply account\n"
        let part = "2026-01-05 Office chair\n    Office  $200\n    Bank\n"
        let files = try JournalFiles(["top.journal": top, "part.journal": part])
        defer { files.remove() }
        let manager = try LedgerManager(store: PlainTextJournalStore(url: files.url("top.journal")))
        let entry = try #require(manager.currentJournal.transactions.first)
        #expect(entry.postings.first?.writtenAccountName == "Office")
        #expect(try manager.remove(.transaction(entry)))
        let rebuilt = try Transaction(date: entry.date, description: entry.description, postings: entry.postings)
        try manager.add(.transaction(rebuilt))
        #expect(try files.read("top.journal").contains("Business:Office"))
        #expect(try manager.remove(.transaction(rebuilt)))
        #expect(try files.read("top.journal") == top)
        #expect(try files.read("part.journal") == "")
    }
}
