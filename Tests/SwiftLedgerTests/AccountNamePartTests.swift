import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 refuses an account name with an empty part, where hledger 1
/// read it as a plain name. The conformance corpus pins the verdicts on a
/// file; these pin where the parser says so, and that a name built in code is
/// refused before it is written on a line the next parse would refuse
/// (issue #151). A posting's account whose final part is in braces and is not
/// a lot name is a lot error hledger skips under `-I`, so it loads and
/// `Ledger.checkLots()` reports it.
@Suite("account names hledger 2.0 refuses") struct AccountNamePartTests {
    private static func dollars(_ quantity: Decimal) -> Amount {
        Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true)
    }

    private static func isInvalidAccountName(_ error: any Error) -> Bool {
        if case .invalidAccountName = (error as? LedgerError)?.withoutLocation { return true }
        return false
    }

    @Test(arguments: [
        "2024-01-01 x\n    a  $1\n    Assets::Cash", "2024-01-01 x\n    a  $1\n    b  $-1\n    (:Cash)  $1",
        "account Assets:",
    ])
    func `the file is refused at the line that writes the name`(text: String) {
        #expect {
            try JournalParser().parse("; header\n" + text)
        } throws: { error in
            Self.isInvalidAccountName(error) && (error as? LedgerError)?.line == text.split(separator: "\n").count + 1
        }
    }

    @Test(arguments: ["Assets::Cash", ":Assets", "Assets:"])
    func `a posting built in code with a name hledger refuses is refused`(name: String) {
        #expect {
            try Transaction(
                date: JournalDate(year: 2024, month: 1, day: 1), description: "x",
                postings: [
                    Posting(accountName: name, amount: Self.dollars(1)),
                    Posting(accountName: "b", amount: Self.dollars(-1)),
                ],
            )
        } throws: { Self.isInvalidAccountName($0) }
    }

    @Test(arguments: ["Assets::Cash", ":Assets", "Assets:"])
    func `an account directive built in code with an empty part is refused`(name: String) {
        #expect { try AccountDirective(name: name) } throws: { Self.isInvalidAccountName($0) }
    }

    /// hledger checks the name the line writes, not what an alias makes of
    /// it, and checks a lot part only on a posting.
    @Test
    func `an alias result and an account line in braces are read`() throws {
        let journal = try JournalParser().parse("""
        alias bank = Assets::Bank
        account Assets:{foo}

        2024-01-01 x
            bank  $1
            Equity:Opening

        """)
        #expect(journal.transactions.first?.postings.first?.accountName == "Assets::Bank")
        #expect(journal.accountDirectives.map(\.name) == ["Assets:{foo}"])
    }

    /// Every kind of posting is checked, after its `alias` and `apply
    /// account` lines, and an `account` line is not.
    @Test
    func `a posting booked to a braced part that is no lot name loads and is reported`() throws {
        let journal = try JournalParser().parse("""
        account Assets:{foo}
        alias broker = Broker:{foo}

        2024-01-01 x
            Assets:{2024-01-01}  1 AAPL
            (Assets:{bar})  1 AAPL
            broker  -1 AAPL
            Assets:{2024-01-01, $5}  -1 AAPL
            Assets:{foo}:Cash  1 AAPL
            Assets:Cash
        """)
        let failures = Ledger(journal: journal).checkLots().filter { $0.kind == .invalidLotName }
        #expect(failures.map(\.postingIndex) == [0, 1, 2])
        #expect(failures.compactMap { failure in
            failure.postingIndex.flatMap { failure.transaction?.postings[$0].accountName }
        } == [
            "Assets:{2024-01-01}", "Assets:{bar}", "Broker:{foo}",
        ])
        let built = try Transaction(
            date: JournalDate(year: 2024, month: 1, day: 1), description: "x",
            postings: [
                Posting(accountName: "Assets:{foo}", amount: Self.dollars(1)),
                Posting(accountName: "b", amount: Self.dollars(-1)),
            ],
        )
        #expect(Ledger(journal: Journal(items: [.transaction(built)])).checkLots().count == 1)
    }

    /// What counts as a lot name is hledger 2.0's.
    @Test(arguments: [
        ("2026-01-15, $50", true), ("2026-01-15,$50", true), (" 2026-01-15, \"lbl\", $50 ", true),
        ("2026-01-15, \"x\" $50", true), ("2026-01-15, 50", true), ("2026-01-15, $50,", true),
        ("2026-01-15, \"\", 1.000,5 EUR", true), ("foo", false), ("", false), ("$50", false),
        ("2026-01-15", false), ("2026-01-15, \"lbl\"", false), ("2026/01/15, $50", false),
        ("2026-1-15, $50", false), ("2026-02-30, $50", false), ("$50, 2026-01-15", false),
        ("2026-01-15, $50, \"lbl\"", false), ("2026-01-15,, $50", false), ("2026-01-15, lbl, $50", false),
    ])
    func `a lot name is a date, an optional label and a cost`(text: String, isLotName: Bool) {
        #expect((Transaction.lotSubaccount(of: "Assets:{\(text)}") != nil) == isLotName)
    }
}
