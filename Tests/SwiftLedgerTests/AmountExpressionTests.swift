import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 reads a posting's amount or cost written as arithmetic,
/// `$50.20 + $16.54`, and keeps only the result. Every row below was run
/// through hledger 2.0, which read it as the row says.
@Suite("amount expressions") struct AmountExpressionTests {
    struct Row: CustomTestStringConvertible {
        var written: String
        var quantity: String
        var commodity: String
        var testDescription: String {
            written
        }
    }

    static func entry(_ field: String, _ more: String = "") -> String {
        "2026-01-01 x\n    a    \(field)\n\(more)    b\n"
    }

    static func first(_ text: String) throws -> Posting {
        try #require(JournalParser().parse(text).transactions.first?.postings.first)
    }

    static let rows: [Row] = [
        Row(written: "$50.20 + $16.54", quantity: "66.74", commodity: "$"),
        Row(written: "$10+$5", quantity: "15", commodity: "$"),
        Row(written: "$5 -3", quantity: "2", commodity: "$"),
        Row(written: "5 --3", quantity: "8", commodity: ""),
        Row(written: "5 - - 3", quantity: "8", commodity: ""),
        Row(written: "$10 * 0.15", quantity: "2", commodity: "$"),
        Row(written: "$10.00 * 0.15", quantity: "1.5", commodity: "$"),
        Row(written: "$1.00 * 1.005", quantity: "1", commodity: "$"),
        Row(written: "$1.00 * 1.015", quantity: "1.02", commodity: "$"),
        Row(written: "$10 / 4 * 2", quantity: "5", commodity: "$"),
        Row(written: "2 * 3 EUR + 1", quantity: "7", commodity: "EUR"),
        Row(written: "2 * (3 + $1.00)", quantity: "8", commodity: "$"),
        Row(written: "1,5 EUR * 2", quantity: "3", commodity: "EUR"),
        Row(written: "10 EUR /4", quantity: "2", commodity: "EUR"),
        Row(written: "10 / 4 EUR", quantity: "2", commodity: "EUR"),
        Row(written: "10 \"EUR\"/4", quantity: "2", commodity: "EUR"),
        Row(written: "1 / 1.25 EUR", quantity: "0.8", commodity: "EUR"),
        Row(written: "(5)", quantity: "5", commodity: ""),
        Row(written: "-($1 + $2)", quantity: "-3", commodity: "$"),
        Row(written: "+(+5)", quantity: "5", commodity: ""),
        Row(written: "- $5", quantity: "-5", commodity: "$"),
        Row(written: "1e3 * 2", quantity: "2000", commodity: ""),
        Row(written: "1 000 + 1", quantity: "1001", commodity: ""),
        Row(written: "1 + 2 3", quantity: "24", commodity: ""),
        Row(written: "10 kg/h + 1", quantity: "11", commodity: "kg/h"),
        Row(written: "10 km/ + 1", quantity: "11", commodity: "km/"),
        Row(written: "(5 EUR) + 1", quantity: "6", commodity: "EUR"),
        Row(written: "5) + 1", quantity: "6", commodity: ")"),
        Row(written: "$1 / (0.1 * 2)", quantity: "5", commodity: "$"),
        Row(written: "1E-90 * 1E-90", quantity: "0", commodity: ""),
    ]

    @Test(arguments: rows)
    func `an expression reads as hledger 2.0 reads it`(row: Row) throws {
        let amount = try Self.first(Self.entry(row.written)).amount
        #expect(amount.quantity == Decimal(string: row.quantity))
        #expect(amount.commodity == row.commodity)
    }

    /// What 2.0 refuses, refused at the posting's line, worded as hledger
    /// words it.
    @Test(arguments: [
        ("$1 + 2 EUR", "can't add amounts with different commodities ($ and EUR)"),
        ("5 EUR - $5", "can't subtract amounts with different commodities (EUR and $)"),
        ("$5 * $2", "can't multiply two amounts with commodity symbols; one side of * should be a plain number"),
        ("$5 / $2", "can't divide two amounts with commodity symbols; one side of / should be a plain number"),
        ("$10 / (1 - 1)", "can't divide by zero"),
        ("10 EUR/4", "this / is read as part of the commodity symbol EUR/"),
        ("5 E/ 2", "this / is read as part of the commodity symbol E/"),
        ("($1 + $2", "expecting a closing parenthesis"),
        ("5 +", "unexpected end of the amount, expecting an amount"),
        ("(5) $", "unexpected '$', expecting an operator"),
        ("5 + - -5", "unexpected '-', expecting an amount"),
        ("1E100 * 1E100", "its result is too large"),
    ])
    func `what hledger 2.0 refuses is refused at its line`(written: String, reason: String) {
        #expect { try Self.first(Self.entry(written)) } throws: { error in
            guard let error = error as? LedgerError, error.line == 2,
                  case let .unreadableAmount(_, message) = error.withoutLocation else { return false }
            return message.contains(reason)
        }
    }

    /// A balance assertion or assignment takes an amount, never an expression.
    @Test(arguments: ["$10 = $5 + $5", "= $5 + $5"])
    func `an assertion is no expression`(field: String) {
        #expect { try Self.first(Self.entry(field)) } throws: { error in
            guard let error = error as? LedgerError,
                  case let .unreadableAmount(_, message) = error.withoutLocation else { return false }
            return message.contains("not an amount expression")
        }
    }

    /// Text that was a symbol before expressions existed still reads as one,
    /// and the forms 2.0 refuses keep the refusal that names the symbol.
    @Test(arguments: [("10 (A)", "(A)"), ("/R 10", "/R"), ("10 km/", "km/"), ("10 kg/h", "kg/h"), ("E(R) 10", "E(R)")])
    func `a symbol holding a parenthesis or a slash is still a symbol`(written: String, symbol: String) throws {
        let amount = try Self.first(Self.entry(written)).amount
        #expect(amount == Amount(quantity: 10, commodity: symbol, commodityIsPrefix: written.hasSuffix("10")))
    }

    @Test(arguments: ["(A) 10", "10 /kg"])
    func `a symbol 2.0 reads as arithmetic keeps its own refusal`(written: String) {
        #expect { try Self.first(Self.entry(written)) } throws: { error in
            guard let error = error as? LedgerError,
                  case let .unreadableAmount(_, message) = error.withoutLocation else { return false }
            return message.contains("commodity symbol written")
        }
    }

    /// A file is untrusted: parentheses nest only so deep, a long sum is no
    /// deeper than a short one, and nothing traps.
    @Test
    func `nesting is bounded and a long sum is not`() throws {
        let depth = ExpressionReader.maximumDepth
        let deep = String(repeating: "(", count: depth) + "$1" + String(repeating: ")", count: depth)
        #expect(try Self.first(Self.entry(deep)).amount.quantity == 1)
        #expect { try Self.first(Self.entry("(" + deep + ")")) } throws: { error in
            guard let error = error as? LedgerError,
                  case let .unreadableAmount(_, message) = error.withoutLocation else { return false }
            return message.contains("nest more than \(depth) deep")
        }
        let long = "$1" + String(repeating: " + $1", count: 20000)
        #expect(try Self.first(Self.entry(long)).amount.quantity == 20001)
    }
}
