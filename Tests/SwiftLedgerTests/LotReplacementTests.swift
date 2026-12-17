import Foundation
@testable import SwiftLedger
import Testing

/// `LedgerManager.replace(_:with:)` keeps the lots an entry writes: a
/// replacement that leaves one out is refused with
/// `LedgerError.droppedCostBasis`, and one that carries it over is written.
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
}
