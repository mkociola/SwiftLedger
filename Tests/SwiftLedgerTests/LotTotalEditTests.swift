import Foundation
@testable import SwiftLedger
import Testing

/// A `{{…}}` lot is written back with the total the file wrote while its
/// units are the ones it was written against, and with the total its cost
/// per unit makes once they change, so an edited entry still loads.
@Suite("editing a lot written with its total") struct LotTotalEditTests {
    private static func dollars(_ quantity: Decimal) -> Amount {
        Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true)
    }

    private static func edited(_ text: String, _ change: (Transaction) throws -> Transaction) throws -> String {
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let entry = try #require(manager.currentJournal.transactions.first)
        #expect(try manager.replace(.transaction(entry), with: .transaction(change(entry))))
        let written = JournalSerializer().serialize(manager.currentJournal)
        #expect(throws: Never.self) { try JournalParser().parse(written) }
        return written
    }

    @Test
    func `a lot whose units change is written with the total they cost`() throws {
        let text = "2026-01-10 Bought\n    assets:stocks  10 ABC {{$500}}\n    assets:cash  $-500\n"
        let written = try Self.edited(text) { entry in
            let lot = entry.postings[0]
            let postings = [
                Posting(accountName: lot.accountName, amount: Amount(quantity: 20, commodity: "ABC"),
                        costBasis: lot.costBasis),
                Posting(accountName: "assets:cash", amount: Self.dollars(-1000)),
            ]
            return try Transaction(date: entry.date, description: "Bought more", postings: postings)
        }
        #expect(written.contains("assets:stocks  20 ABC {{$1000}}"))
    }

    @Test
    func `a total rebuilt from its cost per unit is the total the file wrote`() throws {
        let text = "2026-01-10 Bought\n    assets:stocks  3 ABC {{$100}}\n    assets:cash  $-100\n"
        let written = try Self.edited(text) { entry in
            let old = try #require(entry.postings[0].costBasis)
            let basis = CostBasis(date: old.date, label: old.label, cost: old.cost, isTotal: true)
            let postings = [
                Posting(accountName: "assets:stocks", amount: entry.postings[0].amount, costBasis: basis),
                entry.postings[1],
            ]
            return try Transaction(date: entry.date, description: "Bought again", postings: postings)
        }
        #expect(written.contains("3 ABC {{$100}}"))
    }

    @Test
    func `an elided leg pays a total divided among three units in full`() throws {
        let text = "2026-01-10 Bought\n    assets:stocks  3 ABC {{$100}}\n    assets:cash\n"
        let journal = try JournalParser().parse(text)
        #expect(journal.transactions.first?.postings.last?.amount == Self.dollars(-100))
    }
}
