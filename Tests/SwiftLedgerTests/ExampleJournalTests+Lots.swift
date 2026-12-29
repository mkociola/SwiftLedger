import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's lots, written after an amount and as a lot
/// subaccount.
extension ExampleJournalTests {
    private static func dollars(_ quantity: Decimal) -> Amount {
        Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true)
    }

    /// Both spellings after the amount name their lot, the units are paid
    /// for at its cost, and an entry rebuilt from them writes each lot as it
    /// was written.
    @Test
    func `the example's purchase by the lot is paid for at the lots' cost`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let bought = try #require(journal.transactions.first { $0.description == "Bought fund shares by the lot" })
        #expect(bought.postings.map(\.costBasis?.label) == ["first", "second", nil])
        #expect(bought.postings.map(\.costBasis?.cost) == [Self.dollars(100), Self.dollars(102), nil])
        #expect(bought.postings.last?.amount == Self.dollars(-302))

        let revised = try Transaction(
            date: bought.date, description: "Bought fund shares (revised)", postings: bought.postings,
        )
        let replaced = journal.replace(.transaction(bought), with: .transaction(revised))
        #expect(replaced)
        let written = JournalSerializer().serialize(journal)
        #expect(written.contains("\n    Assets:Funds           2 VTI {2024-03-21, \"first\", $100.00}\n"))
        #expect(written.contains("\n    Assets:Funds           1 VTI {$102.00} [2024-03-21] (second)\n"))
    }

    /// The lot subaccount is booked under its parent with the lot its name
    /// gives, and its name is what a rebuilt entry writes.
    @Test
    func `the example's lot subaccount is booked under its parent`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let bought = try #require(journal.transactions.first { $0.description == "Bought into a lot by its name" })
        let lot = try #require(bought.postings.first)
        #expect(lot.accountName == "Assets:Funds")
        #expect(lot.writtenAccountName == "Assets:Funds:{2024-03-22, $101.00}")
        let date = try JournalDate(year: 2024, month: 3, day: 22)
        #expect(lot.costBasis == CostBasis(date: date, cost: Self.dollars(101)))
        #expect(bought.postings.last?.amount == Self.dollars(-101))
        // Its lot shares its date with the one bought for a round sum, so
        // hledger 2.0 numbers both, in the order they are read.
        let ledger = Ledger(journal: journal)
        #expect(ledger.checkLots().isEmpty)
        let labels = ledger.lots().filter { $0.basis.date == date }.map(\.basis.label)
        #expect(labels.sorted { ($0 ?? "") < ($1 ?? "") } == ["0001", "0002"])
    }

    /// The sale's gain is split over two income accounts that no line
    /// types, and both are left out of its balance together, as hledger
    /// 2.0 leaves them out, so the entry loads and can be rebuilt.
    @Test
    func `the example's sale leaves out a gain split over two accounts`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let sold = try #require(journal.transactions.first { $0.description == "Sold a share from the first lot" })
        #expect(sold.postings.map(\.amount) == [
            Amount(quantity: -1, commodity: "VTI"), Self.dollars(110), Self.dollars(-8), Self.dollars(-2),
        ])
        #expect(Ledger(journal: journal).balance(for: "Income:Trading") == [Self.dollars(-8)])
        #expect(throws: Never.self) {
            try Transaction(date: sold.date, description: sold.description, postings: sold.postings)
        }
    }

    /// The elided leg pays a `{{…}}` total in full, and a rebuilt entry
    /// writes the total the file wrote.
    @Test
    func `the example's total cost is paid in full and written back`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let bought = try #require(
            journal.transactions.first { $0.description == "Bought three shares for a round sum" },
        )
        #expect(bought.postings.last?.amount == Self.dollars(-100))
        let revised = try Transaction(
            date: bought.date, description: "Bought three shares (revised)", postings: bought.postings,
        )
        let replaced = journal.replace(.transaction(bought), with: .transaction(revised))
        #expect(replaced)
        #expect(JournalSerializer().serialize(journal).contains("3 VTI {{$100.00}}\n"))
    }

    /// A sale that leaves its gain unwritten takes the oldest lot, and the
    /// ledger counts the gain hledger generates for it, which the journal's
    /// entry does not hold.
    @Test
    func `the example's unwritten gain is generated`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let ledger = Ledger(journal: journal)
        let sold = try #require(
            ledger.transactions().first { $0.description == "Sold a share, the gain left to the ledger" },
        )
        #expect(sold.postings.map(\.lotType) == [.dispose, nil, .gain])
        #expect(sold.postings.first?.costBasis?.label == "first")
        #expect(sold.postings.last?.isGenerated == true)
        #expect(sold.postings.last?.accountName == "revenues:gain")
        #expect(sold.postings.last?.amount == Self.dollars(-12))
        let written = try #require(journal.transactions.first { $0 == sold.asWritten })
        #expect(written.postings.count == 2)
    }

    /// The move between two asset accounts is a transfer: the share keeps
    /// its lot in the account it goes to, and no gain is generated.
    @Test
    func `the example's transfer keeps the lot it moves`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let ledger = Ledger(journal: journal)
        let moved = try #require(
            ledger.transactions().first { $0.description == "Moved the second lot to retirement" },
        )
        #expect(moved.postings.map(\.lotType) == [.transferFrom, .transferTo])
        #expect(moved.postings.map(\.costBasis?.label) == ["second", "second"])
        let held = ledger.lots().filter { $0.account == "Assets:Retirement" && $0.basis.label == "second" }
        #expect(held.map(\.basis.cost?.quantity) == [102])
        #expect(held.map(\.amount) == [Amount(quantity: 1, commodity: "VTI")])
    }

    /// The transfer whose source is elided moves the oldest lot, and an
    /// entry rebuilt from it writes the source elided again.
    @Test
    func `the example's elided transfer source is written elided`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let moved = try #require(
            journal.transactions.first { $0.description == "Moved the oldest share to retirement" },
        )
        let reading = try #require(Ledger(journal: journal).transactions().first { $0.id == moved.id })
        #expect(reading.postings.map(\.lotType) == [.transferTo, .transferFrom])
        #expect(reading.postings.map(\.costBasis?.label) == ["0001", "0001"])
        let revised = try Transaction(
            date: moved.date, description: "Moved the oldest share (revised)", postings: moved.postings,
        )
        let replaced = journal.replace(.transaction(moved), with: .transaction(revised))
        #expect(replaced)
        #expect(JournalSerializer().serialize(journal).contains("\n    Assets:Funds\n"))
    }

    /// The lots carried over are brought in from equity, which takes the
    /// units, and open at the cost they name.
    @Test
    func `the example's carried-over lots come in from equity`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let carried = try #require(
            ledger.transactions().first { $0.description == "Lots carried over from the old broker" },
        )
        #expect(carried.postings.map(\.lotType) == [.transferTo, nil])
        #expect(ledger.balance(for: "Equity:Carried Over") == [Amount(quantity: -2, commodity: "VTI")])
        let held = ledger.lots(asOf: carried.date).filter {
            $0.account == "Assets:Retirement" && $0.basis.cost?.quantity == 95
        }
        #expect(held.map(\.amount) == [Amount(quantity: 2, commodity: "VTI")])
        #expect(ledger.checkLots().isEmpty)
    }

    /// The sale written with conversion postings balances by them, and the
    /// gain its price realises is generated all the same.
    @Test
    func `the example's sale with conversion postings realises its gain`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let sold = try #require(
            ledger.transactions().first { $0.description == "Sold a carried-over share with conversion postings" },
        )
        #expect(sold.postings.map(\.lotType) == [.dispose, nil, nil, nil, .gain])
        #expect(sold.postings.last?.amount == Self.dollars(-25))
        let held = ledger.lots().filter { $0.account == "Assets:Retirement" && $0.basis.cost?.quantity == 95 }
        #expect(held.map(\.amount) == [Amount(quantity: 1, commodity: "VTI")])
    }

    /// The share bought `@ $96` is written `@ $96` when its entry is
    /// rebuilt, the places hledger 2.0 keeps the lot's cost at, where the
    /// dollar style of the file would pad it to `$96.00`.
    @Test
    func `the example's round price keeps its places when rebuilt`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let entry = try #require(journal.transactions.first { $0.description == "Bought a share at a round price" })
        let rebuilt = try Transaction(
            id: entry.id, date: entry.date, description: entry.description, postings: entry.postings,
            balancedIn: journal,
        )
        let replaced = journal.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        #expect(JournalSerializer().serialize(journal).contains("    Assets:Retirement      1 VTI @ $96\n"))
    }

    /// The share bought and sold in one entry is no transfer: the purchase
    /// opens a lot at its cost and the sale takes it, realising the dollar.
    @Test
    func `the example's same-day trade buys a lot and sells it`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let trade = try #require(ledger.transactions().first { $0.description.hasSuffix("sold it the same day") })
        #expect(trade.postings.map(\.lotType) == [.acquire, .dispose, nil, .gain])
        #expect(trade.postings.last?.amount == Self.dollars(-1))
        #expect(ledger.lots().filter { $0.account == "Assets:Trading" }.isEmpty)
    }

    /// The tenth of a share the broker keeps, at the lot's cost and the
    /// sale's price, is left out of the gain generated for the sale.
    @Test
    func `the example's fee in shares is left out of the gain`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let sold = try #require(ledger.transactions().first { $0.description.hasSuffix("a tenth as its fee") })
        #expect(sold.postings.map(\.lotType) == [.acquire, .dispose, nil, nil, .gain])
        #expect(sold.postings.last?.amount == Self.dollars(-27))
        #expect(ledger.checkLots().isEmpty)
    }

    /// The tenth of a share kept back on the way to another broker is handed
    /// to the expense that names its lot, with nothing disposed of. It is
    /// sent on its own, so the account receiving the rest shows it apart.
    @Test
    func `the example's fee kept back from a move is a side of the transfer`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let moved = try #require(ledger.transactions().first { $0.description.hasSuffix("a tenth in kind") })
        #expect(moved.postings.map(\.lotType) == [.transferFrom, .transferFrom, .transferTo, .transferTo, .transferTo])
        #expect(moved.postings.allSatisfy { $0.costBasis?.cost == Self.dollars(94) && $0.price == nil })
        #expect(ledger.lots().filter { $0.account == "Assets:Custody" }.map(\.amount)
            == [Amount(quantity: Decimal(string: "0.9") ?? 0, commodity: "VTI")])
        #expect(ledger.checkLots().isEmpty)
    }

    /// The two sales sharing one payment are both priced per unit, and the
    /// last takes no total of what the first leaves.
    @Test
    func `the example's sales sharing one payment are priced per unit`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let sold = try #require(ledger.transactions().first { $0.description == "Sold both lots for one payment" })
        #expect(sold.postings.map(\.lotType) == [.dispose, .dispose, nil, .gain])
        let unit = PostingPrice.perUnit(Self.dollars(93))
        #expect(sold.postings.prefix(2).allSatisfy { $0.price == unit })
        #expect(sold.postings.last?.amount == Self.dollars(-7))
        #expect(ledger.lots().filter { $0.account == "Assets:Dealing" }.isEmpty)
    }

    /// The income left over by a sale in another currency than the lot's is
    /// its gain, in both.
    @Test
    func `the example's sale for euros gains in two currencies`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let sold = try #require(ledger.transactions().first { $0.description == "Sold it for euros" })
        #expect(sold.postings.map(\.lotType) == [.dispose, nil, .gain, .gain])
        #expect(sold.postings.suffix(2).map(\.amount.quantity) == [96, -90])
    }

    /// The line moving no shares is priced as the sale beside it, though it
    /// names a lot.
    @Test
    func `the example's zero naming a lot shares the payment`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let sold = try #require(ledger.transactions().first { $0.description.hasSuffix("for a lot left alone") })
        #expect(sold.postings.map(\.lotType) == [.dispose, nil, nil, .gain])
        let unit = PostingPrice.perUnit(Self.dollars(95))
        #expect(sold.postings.prefix(2).allSatisfy { $0.price == unit })
        #expect(sold.postings.last?.amount == Self.dollars(-5))
    }

    /// The payment is for the two shares bought, and the one moved beside
    /// them has no price and keeps its lot.
    @Test
    func `the example's purchase beside a transfer takes the whole payment`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        let entry = try #require(ledger.transactions().first { $0.description.hasSuffix("bought two beside it") })
        #expect(entry.postings.map(\.lotType) == [.transferFrom, .transferTo, .acquire, nil])
        #expect(entry.postings.map(\.price) == [nil, nil, .total(Self.dollars(190)), nil])
        let costs = ledger.lots().filter { $0.account == "Assets:Reserve" }.map(\.basis.cost)
        #expect(costs == [Self.dollars(94), Self.dollars(95)])
        #expect(ledger.checkLots().isEmpty)
    }

    /// The gift's elided line takes the shares from their lot, and the
    /// rebate to the gain account counts toward the balance, since no line
    /// the file writes takes from a lot.
    @Test
    func `the example's gift by an elided line counts the gain posting`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let gift = try #require(journal.transactions.first { $0.description.hasPrefix("Gave the shares to charity") })
        #expect(gift.postings.map(\.amount) == [
            Amount(quantity: 2, commodity: "VXUS"), Self.dollars(-5), Self.dollars(5),
            Amount(quantity: -2, commodity: "VXUS"),
        ])
        let ledger = Ledger(journal: journal)
        let reading = try #require(ledger.transactions().first { $0.id == gift.id })
        #expect(reading.postings.map(\.lotType) == [nil, nil, nil, .dispose])
        #expect(ledger.lots().filter { $0.account == "Assets:Gifts" }.isEmpty)
        #expect(ledger.checkLots().isEmpty)
    }
}
