import Foundation
@testable import SwiftLedger
import Testing

/// A posting adding to a lot subaccount, `Assets:Broker:{2024-01-15, $5}`,
/// with no price of its own, is balanced at the cost the lot names, as
/// `hledger -I` 2.0 balances it, and keeps its account. hledger without `-I`
/// tracks the lot, books the posting under the parent account and checks
/// every disposal, which SwiftLedger does not yet do, so the conformance
/// corpus, judged by hledger without `-I`, cannot pin these; each verdict
/// below is the one `hledger -I print -x` gives.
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
        #expect(bought.postings[0].accountName.hasSuffix("}"))
    }

    @Test
    func `a posting taking from a lot is balanced like any other`() throws {
        let sold = try Self.entry("    Assets:{2024-01-15, $5}  -2 X\n    Assets:Cash\n")
        #expect(sold.postings[1].amount == Amount(quantity: 2, commodity: "X"))
    }

    @Test
    func `the lot's cost is never written`() throws {
        let text = "2024-01-01 Bought\n    Assets:{2024-01-15, $5}  2 X\n    Assets:Cash\n"
        var journal = try JournalParser().parse(text)
        let bought = try #require(journal.transactions.first)
        let rebuilt = try Transaction(date: bought.date, description: "Bought again", postings: bought.postings)
        let replaced = journal.replace(.transaction(bought), with: .transaction(rebuilt))
        #expect(replaced)
        let written = JournalSerializer().serialize(journal)
        #expect(!written.contains("@"))
        #expect(try JournalParser().parse(written).transactions.first?.postings.last?.amount == Self.dollars(-10))
    }
}
