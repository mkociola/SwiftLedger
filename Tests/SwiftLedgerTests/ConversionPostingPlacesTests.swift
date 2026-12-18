import Foundation
@testable import SwiftLedger
import Testing

/// A conversion posting records a cost to the places it is written to,
/// trailing zeros included, as hledger 2.0 matches them, so writing one at
/// more places than the file did can turn a balanced entry into one hledger
/// refuses (`HledgerConformanceTests` pins the reading).
@Suite("conversion posting places") struct ConversionPostingPlacesTests {
    /// An entry renamed in a file that writes dollars to the cent keeps
    /// `$135` beside a cost of $135.01, which `$135.00` would not record.
    @Test
    func `a renamed entry writes its conversion posting at the places that record the cost`() throws {
        let text = "2024-01-01 fx\n    assets:euros    €100 @ $1.3501\n    equity:conversion    €-100\n"
            + "    equity:conversion    $135\n    assets:dollars\n\n"
            + "2024-01-02 b\n    assets:dollars    $-1.00\n    equity:x\n"
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let entry = try #require(manager.currentJournal.transactions.first)
        let renamed = try Transaction(
            id: entry.id, date: entry.date, description: "fx renamed", postings: entry.postings,
            balancedIn: manager.currentJournal,
        )
        #expect(try manager.replace(.transaction(entry), with: .transaction(renamed)))
        let written = JournalSerializer().serialize(manager.currentJournal)
        #expect(written.contains("equity:conversion    $135\n    assets:dollars       $-135\n"))
        #expect(!written.contains("$135.00"))
    }
}
