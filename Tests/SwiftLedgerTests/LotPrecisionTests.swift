import Foundation
@testable import SwiftLedger
import Testing

/// The gains `Ledger` generates sum to what the sales fetched less what the
/// lots cost, exactly, as hledger 2.0's do, so the books net to zero: a cost
/// a third of which no number holds is shared out without a remainder.
@Suite("exact lot costs") struct LotPrecisionTests {
    static let sales = "\n2026-02-01 Sold\n    assets:a  -1 ABC @ $40\n    assets:cash\n"
        + "\n2026-02-02 Sold\n    assets:a  -1 ABC @ $40\n    assets:cash\n"
        + "\n2026-02-03 Sold\n    assets:a  -1 ABC @ $40\n    assets:cash\n"

    @Test(arguments: [
        ("commodity ABC  ; lots: AVERAGE\n\n2026-01-10 Bought\n    assets:a  1 ABC @ $10\n    assets:cash\n"
            + "\n2026-01-11 Bought\n    assets:a  2 ABC @ $11\n    assets:cash\n", Decimal(-88)),
        ("commodity ABC  ; lots:\n\n2026-01-10 Bought\n    assets:a  3 ABC {{$100}}\n    assets:cash\n", Decimal(-20)),
    ])
    func `generated gains net to zero`(purchases: String, gain: Decimal) throws {
        let ledger = try Ledger(journal: JournalParser().parse(purchases + Self.sales))
        #expect(ledger.checkLots().isEmpty)
        let dollars = Amount(quantity: gain, commodity: "$", commodityIsPrefix: true)
        #expect(ledger.balance(for: "revenues:gain") == [dollars])
        #expect(BalanceSheet(ledger: ledger).isBalanced)
    }

    /// Units and prices of many places realise the gain to its last digit,
    /// the whole lot sold or a part of it, so that the entry sums to zero
    /// with the lot's cost. Sales sharing a payment unevenly realise the
    /// round number and not a last digit less.
    @Test(arguments: [
        ("0.123456789012345678 ABC {$1000.00000001}", ["-0.123456789012345678 ABC {} @ $1234.12345678"],
         "-28.90413020529492433952934006"),
        ("0.500000000000000000 ABC {$1000.00000001}", ["-0.123456789012345678 ABC {} @ $1234.12345678"],
         "-28.90413020529492433952934006"),
        ("1000000000000000000 ABC {{$3000}}", ["-1000000000000000000 ABC {} @@ $3000.001"], "-0.001"),
        ("1000000000000000000 ABC {$0.000000000000000000001}",
         ["-1000000000000000000 ABC {} @ $0.000000000000000000002"], "-0.001"),
        ("3 ABC {$2}", ["-1 ABC {}", "-1 ABC {}", "-1 ABC {}", "$10"], "-4"),
    ])
    func `a gain is exact to its last digit`(bought: String, sold: [String], gain: String) throws {
        let sale = sold.map { $0.hasPrefix("$") ? "    assets:cash  \($0)\n" : "    assets:a  \($0)\n" }.joined()
        let cash = sold.contains { $0.hasPrefix("$") } ? "" : "    assets:cash\n"
        let text = "commodity ABC  ; lots:\n\n2026-01-10 Bought\n    assets:a  \(bought)\n    assets:cash\n"
            + "\n2026-02-01 Sold\n" + sale + cash
        let ledger = try Ledger(journal: JournalParser().parse(text))
        #expect(ledger.checkLots().isEmpty)
        let expected = try #require(Decimal(string: gain))
        #expect(ledger.balance(for: "revenues:gain").map(\.quantity) == [expected])
        let held = ledger.lots().compactMap { $0.basis.cost(of: $0.amount.quantity)?.quantity }.reduce(0, +)
        let paid = try #require(ledger.balance(for: "assets:cash").first?.quantity)
        #expect(paid + expected + held == 0)
    }

    /// Three units for $10 and one for $2 average $3 each. The first unit
    /// cost is a quotient, and what it is short of a third is not left in the
    /// average, which the sale would show as $2.99…9.
    @Test
    func `an average that comes out even is even`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("""
        commodity ABC  ; lots:

        account assets:pool  ; lots: AVERAGE

        2026-01-15 Bought three
            assets:pool  3 ABC {{$10}}
            assets:cash

        2026-01-16 Bought one
            assets:pool  1 ABC {$2}
            assets:cash

        2026-02-01 Sold
            assets:pool  -1 ABC {} @ $5
            assets:cash
        """))
        let sold = try #require(ledger.transactions().last?.postings.first)
        #expect(sold.costBasis?.cost?.quantity == 3)
        #expect(ledger.balance(for: "revenues:gain").map(\.quantity) == [-2])
    }

    /// A fee of $10 for three units is paid for with $10, and not with three
    /// times a third of it, which would leave the elided line a last digit.
    @Test
    func `a fee at a total price that divides unevenly leaves no cash over`() throws {
        let text = """
        commodity ABC  ; lots:

        2026-01-01 buy
            assets:a      10 ABC {$2}
            assets:cash   $-20

        2026-02-01 move
            assets:a      -5 ABC
            assets:b      2 ABC
            expenses:fee  3 ABC @@ $10
            assets:cash
        """
        let ledger = try Ledger(journal: JournalParser().parse(text))
        #expect(ledger.checkLots().isEmpty)
        let postings = try #require(ledger.transactions().last).postings
        #expect(!postings.contains { $0.accountName == "assets:cash" && !$0.amount.isZero })
        #expect(postings.last?.accountName == "revenues:gain")
        #expect(postings.last?.amount.quantity == -4)
    }

    /// A failed transfer gives its fee back before the entry goes on, so the
    /// purchase for euros finds the pool in dollars and is refused, and the
    /// lots shown are the ones a later sale may take.
    @Test
    func `a failed transfer leaves its pool as it was`() throws {
        let (_, ledger) = try #require(try LotRebuildTests.read("lot-xfer-fee-pooled-other-currency"))
        #expect(ledger.checkLots().map(\.kind) == [.noLotsAvailable, .mixedPoolCommodities])
        #expect(ledger.lots().map(\.amount.quantity) == [1])
    }
}
