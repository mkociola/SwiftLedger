import Foundation
@testable import SwiftLedger
import Testing

/// `LedgerManager.replace(_:with:allowingDroppedLots:)` keeps the lots an entry writes: a
/// replacement that leaves one out is refused with
/// `LedgerError.droppedCostBasis` unless the caller allows it, and one that
/// carries it over is written.
@Suite("replacing an entry that writes a lot") struct LotReplacementTests {
    @Test
    func `a replacement may not drop a lot the entry writes`() throws {
        let text = "2026-01-10 Bought\n    assets:stocks  10 ABC {$50} (first)\n    assets:cash\n\n"
            + "2026-01-11 Bought\n    assets:stocks:{2026-01-11, $50}  10 ABC\n    assets:cash\n"
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        for entry in manager.currentJournal.transactions {
            let stripped = entry.postings.map { posting in
                Posting(accountName: posting.accountName, amount: posting.amount, price: posting.price)
            }
            let rebuilt = try Transaction(date: entry.date, description: "Bought", postings: stripped)
            #expect { try manager.replace(.transaction(entry), with: .transaction(rebuilt)) } throws: { error in
                guard case .droppedCostBasis = error as? LedgerError else { return false }
                return true
            }
            let kept = try Transaction(date: entry.date, description: "Bought again", postings: entry.postings)
            #expect(try manager.replace(.transaction(entry), with: .transaction(kept)))
        }
    }

    /// A lot put right, its cost corrected, is no lot left out.
    @Test
    func `a replacement may correct a lot the entry writes`() throws {
        let text = "2026-01-10 Bought\n    assets:stocks  10 ABC {$50}\n    assets:cash  $-500\n"
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let entry = try #require(manager.currentJournal.transactions.first)
        let dollars = { (quantity: Decimal) in Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true) }
        let postings = [
            Posting(
                accountName: "assets:stocks", amount: entry.postings[0].amount,
                costBasis: CostBasis(cost: dollars(55)),
            ),
            Posting(accountName: "assets:cash", amount: dollars(-550)),
        ]
        let corrected = try Transaction(date: entry.date, description: "Bought", postings: postings)
        #expect(try manager.replace(.transaction(entry), with: .transaction(corrected)))
        #expect(JournalSerializer().serialize(manager.currentJournal).contains("10 ABC {$55}"))
    }

    /// A lot taken away on purpose, after an amount or in an account's name,
    /// is gone from the file and nothing else is, and putting the original
    /// back restores the file byte for byte.
    @Test(arguments: [
        ("assets:stocks", " {$50} (first)"),
        ("assets:stocks:{2026-01-10, $50}", ""),
    ])
    func `a replacement may drop a lot when the caller allows it`(account: String, lot: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ledger")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = { (account: String, lot: String) in
            let column = { (name: String) in name.padding(toLength: 33, withPad: " ", startingAt: 0) }
            return "; my books\n\n2026-01-10 * Bought  ; at the broker\n"
                + "    \(column(account))10 ABC\(lot) @ $50  ; the lot\n"
                + "    \(column("assets:other"))2 XYZ {$5} (kept) @ $5\n    \(column("assets:cash"))$-510\n\n"
                + "2026-01-11 Lunch\n  expenses:food   $7.00\n  assets:cash\n"
        }
        let original = file(account, lot)
        try original.write(to: url, atomically: true, encoding: .utf8)
        let manager = try LedgerManager(store: PlainTextJournalStore(url: url))
        let entry = try #require(manager.currentJournal.transactions.first)
        var postings = entry.postings
        postings[0] = Posting(
            accountName: "assets:stocks", amount: postings[0].amount, price: postings[0].price,
            comment: postings[0].comment,
        )
        let stripped = try Transaction(
            date: entry.date, status: entry.status, description: entry.description,
            postings: postings, comment: entry.comment,
        )
        #expect(throws: LedgerError.self) { try manager.replace(.transaction(entry), with: .transaction(stripped)) }
        #expect(try String(contentsOf: url, encoding: .utf8) == original)

        #expect(try manager.replace(.transaction(entry), with: .transaction(stripped), allowingDroppedLots: true))
        #expect(try String(contentsOf: url, encoding: .utf8) == file("assets:stocks", ""))

        #expect(try manager.replace(.transaction(stripped), with: .transaction(entry)))
        #expect(try String(contentsOf: url, encoding: .utf8) == original)
    }
}
