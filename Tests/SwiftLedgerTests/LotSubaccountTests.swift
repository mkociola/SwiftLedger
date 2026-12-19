import Foundation
@testable import SwiftLedger
import Testing

/// A posting to a lot subaccount, `Assets:Broker:{2024-01-15, $5}`, is
/// booked under the parent account with the lot the name gives, as hledger
/// 2.0 books it, and one adding to the lot with no price of its own is
/// balanced at the lot's cost. The name is kept as written, and a rebuilt
/// entry writes it back, with the lot nowhere else.
@Suite("lot subaccounts") struct LotSubaccountTests {
    private static func entry(_ postings: String) throws -> Transaction {
        try #require(JournalParser().parse("2024-01-01 Bought\n" + postings).transactions.first)
    }

    private static func dollars(_ quantity: Decimal) -> Amount {
        Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true)
    }

    @Test(arguments: [
        ("    Assets:{2024-01-15, $5}  2 X\n    Assets:Cash\n", Decimal(-10)),
        ("    Assets:{2024-01-15, \"lbl\", $5}  2 X\n    Assets:Cash\n", -10),
        ("    Assets:{2024-01-15, $5}  2 X @ $6\n    Assets:Cash\n", -12),
        ("    (Assets:{2024-01-15, $5})  2 X\n    Assets:Cash  $-3\n    Equity  $3\n", -3),
    ])
    func `an addition to a lot is balanced at the lot's cost`(postings: String, cash: Decimal) throws {
        let bought = try Self.entry(postings)
        #expect(bought.postings[1].amount == Self.dollars(cash))
        #expect(bought.postings[0].price == nil || bought.postings[0].price == .perUnit(Self.dollars(6)))
        #expect(bought.postings[0].accountName == "Assets")
        #expect(bought.postings[0].writtenAccountName?.hasSuffix("}") == true)
        #expect(bought.postings[0].costBasis?.cost == Self.dollars(5))
        #expect(bought.postings[0].costBasis?.written == nil)
    }

    @Test
    func `a posting taking from a lot is balanced like any other`() throws {
        let sold = try Self.entry("    Assets:{2024-01-15, $5}  -2 X\n    Assets:Cash\n")
        #expect(sold.postings[1].amount == Amount(quantity: 2, commodity: "X"))
    }

    @Test
    func `a lot written after the amount wins over the name's`() throws {
        let bought = try Self.entry("    Assets:{2024-01-15, $5}  2 X {$6}\n    Assets:Cash\n")
        #expect(bought.postings[0].costBasis?.cost == Self.dollars(6))
        #expect(bought.postings[1].amount == Self.dollars(-12))
    }

    @Test
    func `a rebuilt entry writes the lot in the name alone`() throws {
        let text = "2024-01-01 Bought\n    Assets:{2024-01-15, $5}  2 X\n    Assets:Cash\n"
        var journal = try JournalParser().parse(text)
        let bought = try #require(journal.transactions.first)
        let rebuilt = try Transaction(date: bought.date, description: "Bought again", postings: bought.postings)
        let replaced = journal.replace(.transaction(bought), with: .transaction(rebuilt))
        #expect(replaced)
        let written = JournalSerializer().serialize(journal)
        #expect(written.contains("    Assets:{2024-01-15, $5}  2 X\n"))
        #expect(try JournalParser().parse(written).transactions.first?.postings.last?.amount == Self.dollars(-10))
    }

    @Test
    func `a lot subaccount built in code is booked under its parent`() throws {
        let posting = Posting(
            accountName: "Assets:Broker:{2024-01-15, $5}", amount: Amount(quantity: 2, commodity: "X"),
        )
        #expect(posting.accountName == "Assets:Broker")
        #expect(posting.writtenAccountName == "Assets:Broker:{2024-01-15, $5}")
        #expect(try posting.costBasis?.date == JournalDate(year: 2024, month: 1, day: 15))
        #expect(posting.balancingAmount == Self.dollars(10))
    }
}
