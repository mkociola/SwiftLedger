import Foundation
@testable import SwiftLedger
import Testing

/// A rebuilt entry keeps each expression that still books the same posting.
@Suite("amount expressions written back") struct AmountExpressionWritingTests {
    static let journal = """
    2026-01-01 dinner split three ways
        liabilities:card         $-107.00
        assets:receivable:ana    ($92.00 + $15.00) / 3
        assets:receivable:raj    ($92.00 + $15.00) / 3
        expenses:food

    2026-01-02 pounds
        assets:gbp    1 GBP @ (1 / 1.14 EUR)
        assets:eur

    """

    @Test
    func `an untouched entry writes its expressions back`() throws {
        let journal = try JournalParser().parse(Self.journal)
        #expect(JournalSerializer().serialize(journal) == Self.journal)
        let split = try #require(journal.transactions.first)
        #expect(split.postings[1].amount.quantity == Decimal(string: "35.67"))
    }

    @Test
    func `a rebuilt entry keeps both amount and price expressions`() throws {
        var journal = try JournalParser().parse(Self.journal)
        for old in journal.transactions {
            let rebuilt = try Transaction(
                id: old.id, date: old.date, description: old.description, postings: old.postings,
            )
            let replaced = journal.replace(.transaction(old), with: .transaction(rebuilt))
            #expect(replaced)
        }
        let text = JournalSerializer().serialize(journal)
        #expect(text.contains("    assets:receivable:ana    ($92.00 + $15.00) / 3\n"))
        #expect(text.contains("    assets:gbp    1 GBP @ (1 / 1.14 EUR)\n"))
        let reread = try JournalParser().parse(text)
        #expect(reread.transactions.map(\.postings) == journal.transactions.map(\.postings))
    }

    private func clearing(_ text: String, edit: (inout [Posting]) -> Void = { _ in }) throws -> String {
        var journal = try JournalParser().parse(text)
        let old = try #require(journal.transactions.first)
        let data = try PropertyListEncoder().encode(old.postings)
        var postings = try PropertyListDecoder().decode([Posting].self, from: data)
        edit(&postings)
        let cleared = try Transaction(
            id: old.id, date: old.date, status: .cleared, description: old.description,
            postings: postings, balancedIn: journal,
        )
        let replaced = journal.replace(.transaction(old), with: .transaction(cleared))
        #expect(replaced)
        return JournalSerializer().serialize(journal)
    }

    @Test
    func `clearing keeps the exact posting line across coding and aliases`() throws {
        let text = """
        alias chk = Assets:Checking
        commodity USD 1.00  ; alias: $
        2026-01-05 Market
            Expenses:Food     $12.50 * 2
            chk

        """
        #expect(try clearing(text) == text.replacingOccurrences(of: " Market", with: " * Market"))
    }

    @Test
    func `a new amount replaces the expression`() throws {
        let text = "2026-01-05 Market\n    (Food)     $12.50 * 2\n"
        let saved = try clearing(text) { postings in
            postings[0] = Posting(
                accountName: "Food", kind: .virtual,
                amount: Amount(quantity: 30, commodity: "$", commodityIsPrefix: true),
            )
        }
        #expect(!saved.contains("* 2"))
        #expect(try JournalParser().parse(saved).transactions.first?.postings.first?.amount.quantity == 30)
    }

    @Test
    func `only the expression that would round differently falls back to its value`() throws {
        let text = "2026-01-05 Split\n    (a)     $100 / 3\n    (b)\t\t$5 * 2  ; note\n"
        let saved = try clearing(text) { postings in
            postings.append(Posting(
                accountName: "c", kind: .virtual,
                amount: Amount(quantity: Decimal(string: "0.01")!, commodity: "$", commodityIsPrefix: true),
            ))
        }
        #expect(!saved.contains("$100 / 3"))
        #expect(saved.contains("    (b)\t\t$5 * 2  ; note\n"))
        #expect(try JournalParser().parse(saved).transactions.first?.postings.first?.amount.quantity == 33)
    }

    @Test
    func `an assignment counts toward the places an expression keeps`() throws {
        let text = "2026-01-05 Split\n    a     $100 / 3\n    b     = -$33.33\n"
        let saved = try clearing(text)
        #expect(saved.contains("    a     $100 / 3\n"))
        let entry = try #require(JournalParser().parse(saved).transactions.first)
        #expect(entry.postings.first?.amount.quantity == Decimal(string: "33.33"))
    }

    @Test
    func `the manager books a fallen back expression as the file reads it`() throws {
        let text = "2026-01-05 Split\n    (a)  $100 / 3\n"
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let old = try #require(manager.currentJournal.transactions.first)
        let cents = try Amount(quantity: #require(Decimal(string: "0.01")), commodity: "$", commodityIsPrefix: true)
        let cleared = try Transaction(
            id: old.id, date: old.date, status: .cleared, description: old.description,
            postings: old.postings + [Posting(accountName: "c", kind: .virtual, amount: cents)],
            balancedIn: manager.currentJournal,
        )
        #expect(try manager.replace(.transaction(old), with: .transaction(cleared)))
        let saved = JournalSerializer().serialize(manager.currentJournal)
        let reread = try JournalParser().parse(saved)
        #expect(manager.currentJournal.transactions.map(\.postings) == reread.transactions.map(\.postings))
    }

    @Test(arguments: ["    (a)  $50 * 2", "    ; hidden", "    (a)  $5 * 2\n    (b)  $7"])
    func `stale or malformed expression metadata cannot replace a posting`(_ line: String) throws {
        let saved = try clearing("2026-01-05 Split\n    (a)  $5 * 2\n") { $0[0].expressionLine = line }
        let entry = try #require(JournalParser().parse(saved).transactions.first)
        #expect(entry.postings.map(\.amount.quantity) == [10])
    }
}
