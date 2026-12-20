import Foundation
@testable import SwiftLedger
import Testing

/// `Ledger` reads a journal's lots as hledger 2.0 does and reports on the
/// entries that makes of it, while the journal keeps the entries as written.
/// The conformance corpus pins what the entries hold; this pins how they
/// relate to the journal's and how a failure is reported.
@Suite("tracking lots") struct LotTrackingTests {
    static let text = """
    commodity ABC  ; lots:

    2026-01-10 Bought
        assets:stocks  10 ABC @ $50
        assets:cash

    2026-02-01 Sold
        assets:stocks  -4 ABC @ $70
        assets:cash

    """

    /// A sale's entry as `Ledger` gives it holds the gain hledger generates,
    /// and is still the journal's entry: removing or replacing it finds that
    /// one, and nothing generated reaches the file.
    @Test
    func `a derived entry finds the entry it was derived from`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.text))
        let sold = try #require(ledger.transactions().last)
        #expect(sold.postings.map(\.lotType) == [.dispose, nil, .gain])
        #expect(sold.postings.last?.isGenerated == true)
        let written = try #require(ledger.journal.transactions.last)
        #expect(sold != written && sold.asWritten == written)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(sold) == (encoder.encode(written)))

        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        #expect(try manager.replace(.transaction(sold), with: .transaction(sold)))
        let serialized = JournalSerializer().serialize(manager.currentJournal)
        #expect(!serialized.contains("revenues:gain"))
        #expect(serialized.contains("    assets:stocks  -4 ABC @ $70\n"))
        #expect(try manager.remove(.transaction(sold)))
        #expect(manager.currentJournal.transactions.count == 1)
    }

    /// A sale whose gain an edit to its purchase changed is a new value, so
    /// a list fed `Ledger.transactions()` redraws it, and is still found by
    /// the entry its file writes.
    @Test
    func `a derived entry whose gain changed is not equal to the old one`() throws {
        var journal = try JournalParser().parse(Self.text)
        let before = try #require(Ledger(journal: journal).transactions().last)
        let bought = try #require(journal.transactions.first)
        let dearer = try Transaction(
            id: bought.id, date: bought.date, description: bought.description,
            postings: [
                Posting(
                    accountName: "assets:stocks", amount: bought.postings[0].amount,
                    price: .perUnit(Amount(quantity: 60, commodity: "$", commodityIsPrefix: true)),
                ),
                Posting(
                    accountName: "assets:cash", amount: Amount(quantity: -600, commodity: "$", commodityIsPrefix: true),
                ),
            ],
        )
        let replaced = journal.replace(.transaction(bought), with: .transaction(dearer))
        #expect(replaced)
        let after = try #require(Ledger(journal: journal).transactions().last)
        #expect(before.asWritten == after.asWritten)
        #expect(before != after)
        let removed = journal.remove(.transaction(after))
        #expect(removed)
    }

    /// A disposal that cannot take its units takes none, so the next one
    /// takes from the lots as they were, and only the first is reported.
    @Test
    func `a failed disposal leaves the lots for the next one`() throws {
        let text = Self.text + """

        2026-02-02 Sold too many
            assets:stocks  -7 ABC @ $70
            assets:cash

        2026-02-03 Sold the rest
            assets:stocks  -6 ABC @ $70
            assets:cash

        """
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let failures = ledger.checkLots()
        #expect(failures.map(\.kind) == [.insufficientLots])
        #expect(failures.first?.transaction?.description == "Sold too many")
        #expect(failures.first?.postingIndex == 0)
        #expect(failures.first?.message
            == "Insufficient lots for commodity ABC in account assets:stocks: need 7 but only 6 available")
        #expect(ledger.lots().isEmpty)
        let gain = Amount(quantity: -200, commodity: "$", commodityIsPrefix: true)
        #expect(ledger.balance(for: "revenues:gain") == [gain])
    }

    /// The lots held on a date leave out what later entries do to them.
    @Test
    func `lots are held as of a date`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.text))
        let date = try JournalDate(year: 2026, month: 1, day: 31)
        let held = ledger.lots(asOf: date)
        #expect(held.map(\.account) == ["assets:stocks"])
        #expect(held.first?.amount.quantity == 10)
        #expect(try held.first?.basis.date == JournalDate(year: 2026, month: 1, day: 10))
        #expect(ledger.lots().first?.amount.quantity == 6)
    }

    /// A lot balance's cost writes its symbol where the postings of the lot
    /// write it.
    @Test
    func `a lot balance keeps the side of its cost's symbol`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.text))
        let cost = try #require(ledger.lots().first?.basis.cost)
        #expect(cost.commodityIsPrefix)
        #expect(cost.description == "$50")
    }

    /// A transfer in an entry that fails over another commodity still
    /// delivers its units, so that a later sale finds them where they went.
    @Test
    func `a transfer beside a failing posting still delivers its lots`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("""
        commodity ABC  ; lots:

        2024-01-01 Bought
            assets:a  10 ABC @ $50
            assets:cash  $-500

        2024-01-02 Moved, and a lot bought at two costs
            assets:a  -4 ABC
            assets:b  4 ABC
            assets:c  1 XYZ {$10} @ $12
            assets:cash  $-12

        2024-01-03 Sold
            assets:b  -4 ABC @ $60
            assets:cash  $240
            revenues:gain

        """))
        #expect(ledger.checkLots().map(\.kind) == [.basisDiffersFromCost])
        #expect(ledger.lots().filter { $0.amount.commodity == "ABC" }.map(\.account) == ["assets:a"])
        #expect(
            ledger.balance(for: "revenues:gain") == [Amount(quantity: -40, commodity: "$", commodityIsPrefix: true)],
        )
    }

    /// A transfer whose destination fails, an elided line taking two
    /// commodities, holds back its own commodity alone: another commodity
    /// the entry transfers still reaches the account it is sent to.
    @Test
    func `a failing destination holds back its own commodity alone`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("""
        commodity ABC  ; lots:
        commodity XYZ  ; lots:

        2024-01-01 Bought
            assets:a  5 ABC @ $10
            assets:a  3 XYZ @ $20
            assets:cash

        2024-01-02 Moved
            assets:a  -5 ABC
            assets:a  -3 XYZ
            assets:a  $-10
            assets:c  3 XYZ
            assets:b

        """))
        #expect(ledger.checkLots().map(\.kind) == [.mismatchedTransfer])
        #expect(ledger.lots().filter { $0.amount.commodity == "XYZ" }.map(\.account) == ["assets:c"])
    }

    /// A transfer that cannot send its units takes none, the fee split off
    /// it included, so a later sale still finds every unit the source held.
    @Test
    func `a failing transfer puts back the units its fee took`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("""
        commodity ETH  ; lots:

        2024-01-01 Bought
            assets:a  9 ETH @ $10
            assets:cash

        2024-01-02 Moved too many
            assets:a  -10 ETH
            assets:b  9.99 ETH
            expenses:fees  0.01 ETH @ $10

        2024-01-03 Sold
            assets:a  -9 ETH @ $12
            assets:cash

        """))
        let failures = ledger.checkLots()
        #expect(failures.map(\.kind) == [.insufficientLots])
        #expect(failures.first?.transaction?.description == "Moved too many")
        #expect(ledger.lots().isEmpty)
    }

    /// A lot's units are summed by commodity, whichever side of the number
    /// each posting writes it on, so a sale written `ABC -2` empties the lot
    /// bought as `2 ABC`.
    @Test
    func `a sale writing the commodity first empties the lot`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("""
        commodity ABC  ; lots:

        2024-01-01 Bought
            assets:a  2 ABC @ $50
            assets:cash

        2024-02-01 Sold
            assets:a  ABC -2 @ $70
            assets:cash  $140
            income:gains

        """))
        #expect(ledger.checkLots().isEmpty)
        #expect(ledger.lots().isEmpty)
    }

    /// A lot opened from equity keeps the places its cost was written with,
    /// as a lot bought does, so `{$50.4}` names no lot written `{$50.0}`.
    @Test
    func `an opened lot is named by its cost at the places it was written with`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("""
        2024-01-01 Opened
            assets:a  2 ABC {$50.0}
            equity:opening

        2024-02-01 Sold
            assets:a  -2 ABC {$50.4} @ $60
            assets:cash  $120
            income:gains

        """))
        #expect(ledger.checkLots().map(\.kind) == [.noLotsMatching])
    }
}
