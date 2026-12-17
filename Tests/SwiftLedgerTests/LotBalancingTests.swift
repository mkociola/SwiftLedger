import Foundation
@testable import SwiftLedger
import Testing

/// How an entry holding a lot balances when it loads, as hledger 2.0
/// balances it with lots on: an addition to a lot at the lot's cost, and a
/// disposal with its gain left out. Each verdict is plain `hledger` 2.0's
/// (issue #151).
@Suite("balancing an entry that holds a lot") struct LotBalancingTests {
    private static let bought = "2026-01-10 Bought\n    assets:stocks  10 ABC {$50}\n    assets:cash\n\n"

    private static func journal(_ text: String) throws -> Journal {
        try JournalParser().parse(text)
    }

    private static func dollars(_ quantity: Decimal) -> Amount {
        Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true)
    }

    @Test(arguments: [
        "account revenues:gain  ; type: G\n",
        "account income:zeta  ; type: G\n",
        "",
    ])
    func `a gain posting takes no part in a disposal's balance`(declarations: String) throws {
        let gain = declarations.isEmpty ? "revenues:gain" : String(declarations.dropFirst(8).prefix { $0 != " " })
        let text = declarations + Self.bought
            + "2026-02-01 Sold\n    assets:stocks  -5 ABC {} @ $70\n    assets:cash  $350\n    \(gain)  $-100\n"
        #expect(try Self.journal(text).transactions.count == 2)
    }

    @Test
    func `a gain declared below the entry still counts`() throws {
        let text = Self.bought + "2026-02-01 Sold\n    assets:stocks  -5 ABC {} @ $70\n    assets:cash  $350\n"
            + "    income:zeta  $-100\n\naccount income:zeta  ; type: G\n"
        #expect(try Self.journal(text).transactions.count == 2)
    }

    @Test
    func `an undeclared gain is found when the entry balances without it`() throws {
        let text = Self.bought + "2026-02-01 Sold\n    assets:stocks  -5 ABC {} @ $70\n    assets:cash  $350\n"
            + "    income:trading  $-100\n"
        #expect(try Self.journal(text).transactions.count == 2)
        let withFee = Self.bought + "2026-02-01 Sold\n    assets:stocks  -5 ABC {} @ $70\n    assets:cash  $345\n"
            + "    expenses:fees  $5\n    income:trading  $-100\n"
        #expect(throws: LedgerError.self) { try Self.journal(withFee) }
    }

    @Test
    func `an acquisition leaves its gain posting in the balance`() {
        let text = "2026-01-10 Bought\n    assets:stocks  10 ABC {$50}\n    assets:cash  $-500\n"
            + "    revenues:gain  $-1\n"
        #expect(throws: LedgerError.self) { try Self.journal(text) }
    }

    @Test
    func `cash and gain may both leave their amounts out`() throws {
        let text = "account revenues:gain  ; type: G\n\n" + Self.bought
            + "2026-02-01 Sold\n    assets:stocks  -5 ABC {} @ $70\n    assets:cash\n    revenues:gain\n"
        let journal = try Self.journal(text)
        let sold = try #require(journal.transactions.last)
        #expect(sold.postings[1].amount == Self.dollars(350))
        #expect(sold.postings[2].isElidedGain)
        #expect(sold.postings[2].amount == Amount(quantity: 0, commodity: ""))
        let rebuilt = try Transaction(date: sold.date, description: "Sold again", postings: sold.postings)
        var edited = journal
        let replaced = edited.replace(.transaction(sold), with: .transaction(rebuilt))
        #expect(replaced)
        #expect(JournalSerializer().serialize(edited).hasSuffix("    revenues:gain\n"))
    }

    @Test
    func `two gain postings may not both leave their amounts out`() {
        let text = "account revenues:gain  ; type: G\naccount revenues:other  ; type: G\n\n" + Self.bought
            + "2026-02-01 Sold\n    assets:stocks  -5 ABC {} @ $70\n    assets:cash  $350\n"
            + "    revenues:gain\n    revenues:other\n"
        #expect { try Self.journal(text) } throws: { error in
            (error as? LedgerError)?.withoutLocation == .multipleElidedPostings
        }
    }

    @Test
    func `a commodity tagged lots is tracked outside the accounts tagged NONE`() throws {
        let declared = "commodity ABC  ; lots:\naccount assets:ira  ; lots: NONE\n\n"
        let sale = "2026-02-01 Sold\n    ACCOUNT  -5 ABC @ $70\n    assets:cash  $350\n    revenues:gain  $-100\n"
        let tracked = declared + "2026-01-10 Bought\n    assets:stocks  10 ABC @ $50\n    assets:cash\n\n"
        #expect(try Self.journal(tracked + sale.replacingOccurrences(of: "ACCOUNT", with: "assets:stocks"))
            .transactions.count == 2)
        #expect(throws: LedgerError.self) {
            try Self.journal(tracked + sale.replacingOccurrences(of: "ACCOUNT", with: "assets:ira"))
        }
    }

    @Test
    func `units moved between lots are not paid for`() throws {
        let text = Self.bought + "2026-02-01 Moved\n    assets:stocks  -10 ABC {}\n    assets:other  10 ABC {$60}\n"
        #expect(try Self.journal(text).transactions.count == 2)
    }

    @Test
    func `a short lot is added to by a negative amount in a liability`() {
        let text = "2026-01-10 Sold short\n    liabilities:broker  -10 ABC {$50}\n    assets:cash  $600\n"
        #expect(throws: LedgerError.self) { try Self.journal(text) }
    }

    @Test
    func `units a conversion account takes leave the gain in the balance`() {
        let text = Self.bought + "2026-02-01 Sold\n    assets:stocks  -5 ABC {}\n    equity:conversion  5 ABC\n"
            + "    equity:conversion  $-250\n    assets:cash  $350\n    revenues:gain  $-100\n"
        #expect(throws: Never.self) { try Self.journal(text) }
    }

    @Test
    func `an entry built in code balances by the journal's declarations`() throws {
        let text = "account income:zeta  ; type: G\n\n" + Self.bought
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: Ledger(journal: Self.journal(text))))
        let stocks = Amount(quantity: -5, commodity: "ABC")
        let sale = try Transaction(
            date: JournalDate(year: 2026, month: 2, day: 1), description: "Sold",
            postings: [
                Posting(accountName: "assets:stocks", amount: stocks, price: .perUnit(Self.dollars(70)),
                        costBasis: CostBasis()),
                Posting(accountName: "assets:cash", amount: Self.dollars(350)),
                Posting(accountName: "income:zeta", amount: Self.dollars(-100)),
            ],
            written: nil, lots: LotContext(journal: Self.journal(text)),
        )
        if case .unbalanced = manager.balance(of: sale.postings).real { Issue.record("the gain counted") }
        try manager.add(.transaction(sale))
    }
}
