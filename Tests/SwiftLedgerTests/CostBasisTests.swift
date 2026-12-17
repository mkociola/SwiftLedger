import Foundation
@testable import SwiftLedger
import Testing

/// The lot an amount belongs to, written after it in hledger's spelling or
/// Ledger's, as hledger 2.0 reads it. Each verdict here is `hledger -I
/// print`'s; the `lot-ann-*` conformance journals pin the same forms against
/// hledger's JSON.
@Suite("cost basis annotations") struct CostBasisTests {
    private static func posting(_ field: String) throws -> Posting {
        let text = "2026-01-15 Bought\n    assets:stocks  \(field)\n    assets:cash\n"
        return try #require(JournalParser().parse(text).transactions.first?.postings.first)
    }

    private static func dollars(_ quantity: Decimal) -> Amount {
        Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true)
    }

    /// Each lot is shown as `DATE|LABEL|COST`, `-` for a part not written.
    @Test(arguments: [
        ("10 ABC {2026-01-10, \"first\", $50}", "2026-01-10|first|$50"),
        ("10 ABC{ 2026-01-10 , \"a;b\" , $50 }", "2026-01-10|a;b|$50"),
        ("10 ABC {{$500}}", "-|-|$50"),
        ("10 ABC {=$50}", "-|-|$50"),
        ("10 ABC {$50,}", "-|-|$50"),
        ("10 ABC {}", "-|-|-"),
        ("10 ABC {\"\"}", "-||-"),
        ("10 ABC {$50} [2026-01-10] (first lot)", "2026-01-10|first lot|$50"),
        ("10 ABC [2026-01-10] (n) {$50}", "2026-01-10|n|$50"),
        ("10 ABC @ $50 (a;b) {$50}", "-|a;b|$50"),
        ("10 ABC {$50} (($60)) (n)", "-|n|$50"),
        ("10 ABC {$50} (@) $50", "-|-|$50"),
        ("10 ABC (a\"b) {$50}", "-|ab|$50"),
    ])
    func `every form hledger reads names the lot it writes`(field: String, lot: String) throws {
        let basis = try #require(try Self.posting(field).costBasis)
        let cost = basis.cost.map { "\($0.commodity)\($0.quantity)" }
        #expect([basis.date?.description ?? "-", basis.label ?? "-", cost ?? "-"].joined(separator: "|") == lot)
    }

    @Test
    func `a virtual cost is a cost and a valuation expression is dropped`() throws {
        let posting = try Self.posting("10 ABC (@) $50 (($60))")
        #expect(posting.price == .perUnit(Self.dollars(50)))
        #expect(posting.costBasis == nil)
    }

    @Test
    func `a parenthesis straight after a symbol is the symbol's`() throws {
        let posting = try Self.posting("10 E(R)")
        #expect(posting.amount.commodity == "E(R)")
        #expect(posting.costBasis == nil)
    }

    @Test
    func `a short Ledger date takes the year in force`() throws {
        let text = "Y 2020\n2026-01-15 Bought\n    assets:stocks  10 ABC [01-15]\n    assets:cash  -10 ABC\n"
        let posting = try #require(JournalParser().parse(text).transactions.first?.postings.first)
        #expect(try posting.costBasis?.date == JournalDate(year: 2020, month: 1, day: 15))
    }

    @Test
    func `a semicolon in a label opens no comment`() throws {
        let posting = try Self.posting("10 ABC {2026-01-10, \"a;b\", $50}  ; note")
        #expect(posting.costBasis?.label == "a;b")
        #expect(posting.comment == "note")
    }

    @Test(arguments: [
        "10 ABC {2026-01-15 $50}", "10 ABC {\"a\" $50}", "10 ABC {\"a\",}", "10 ABC {$50, 2026-01-15}",
        "10 ABC {2026/01/15, $50}", "10 ABC {2026-02-30, $50}", "10 ABC {\"a\", $50} [2026-01-15]",
        "10 ABC {$50} {2026-01-15}", "10 ABC [2026-01-15] [2026-01-16]", "10 ABC (a) (b)",
        "10 ABC {$50} = 10 ABC {$50}", "10 ABC = 10 ABC [2026-01-15]", "{$50}", "10 ABC [2026-01-15",
        "10 ABC (a(b)c)", "10 ABC[2026-01-15]",
    ])
    func `what hledger refuses is refused at the posting's line`(field: String) {
        #expect { try Self.posting(field) } throws: { error in
            guard let error = error as? LedgerError else { return false }
            return error.line == 2
        }
    }

    @Test
    func `a rebuilt entry writes the lot as the file wrote it`() throws {
        let text = "2026-01-15 Bought\n    assets:stocks  10 ABC {$50} [2026-01-10] (first)\n    assets:cash\n"
        var journal = try JournalParser().parse(text)
        let bought = try #require(journal.transactions.first)
        let rebuilt = try Transaction(date: bought.date, description: "Bought again", postings: bought.postings)
        let replaced = journal.replace(.transaction(bought), with: .transaction(rebuilt))
        #expect(replaced)
        let written = JournalSerializer().serialize(journal)
        #expect(written.contains("10 ABC {$50} [2026-01-10] (first)\n"))
        #expect(try JournalParser().parse(written).transactions.first?.postings == rebuilt.postings)
    }

    @Test
    func `a lot built in code is written in hledger's spelling`() throws {
        let date = try JournalDate(year: 2026, month: 1, day: 10)
        let lot = CostBasis(date: date, label: "first", cost: Self.dollars(50))
        let total = CostBasis(cost: Self.dollars(50), isTotal: true)
        let entry = try Transaction(
            date: JournalDate(year: 2026, month: 1, day: 15), description: "Bought",
            postings: [
                Posting(accountName: "assets:stocks", amount: Amount(quantity: 10, commodity: "ABC"), costBasis: lot),
                Posting(accountName: "assets:stocks", amount: Amount(quantity: 2, commodity: "ABC"), costBasis: total),
                Posting(accountName: "assets:cash", amount: Self.dollars(-600)),
            ],
        )
        let written = JournalSerializer().serialize(Journal(items: [.transaction(entry)]))
        #expect(written.contains("10 ABC {2026-01-10, \"first\", $50.00}"))
        #expect(written.contains("2 ABC {{$100.00}}"))
        let read = try #require(JournalParser().parse(written).transactions.first)
        #expect(read.postings.map(\.costBasis?.cost) == entry.postings.map(\.costBasis?.cost))
    }

    @Test
    func `old JSON without a lot still decodes`() throws {
        let json = #"{"accountName":"a","amount":{"quantity":1,"commodity":"$","commodityIsPrefix":true}}"#
        let posting = try JSONDecoder().decode(Posting.self, from: Data(json.utf8))
        #expect(posting.costBasis == nil)
        #expect(!posting.isElidedGain)
        let lot = try Self.posting("10 ABC {$50} (first)")
        let back = try JSONDecoder().decode(Posting.self, from: JSONEncoder().encode(lot))
        #expect(back == lot)
    }
}
