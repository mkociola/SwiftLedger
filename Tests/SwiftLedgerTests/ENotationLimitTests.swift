import Foundation
@testable import SwiftLedger
import Testing

/// A number in E notation is held exactly when its exponent lies within
/// what a `Decimal` holds, and refused cleanly past it, however long the
/// exponent hledger would spend on. hledger prints `1E127` and `1E-128` with
/// every digit; the conformance fixtures hold a mantissa in an `Int`, which
/// cannot, so these are pinned here.
@Suite("E notation limits") struct ENotationLimitTests {
    @Test(arguments: ["1E127", "1E-128", "12E120"])
    func `a number a Decimal holds is read exactly`(number: String) throws {
        let journal = try JournalParser().parse("2024-01-01 x\n    a  \(number) X\n    b\n")
        let amount = try #require(journal.transactions.first?.postings.first?.amount)
        #expect(amount.quantity == Decimal(string: number))
    }

    @Test(arguments: [
        "1E128", "1E400", "1E-129", "1E-400", "1.5E300", "1E999999999", "1E-999999999", "1E99999999999999999999",
        "0E-129", "0.0E-128", "0E-32768",
    ])
    func `a number past what a Decimal holds is refused`(number: String) {
        #expect {
            try JournalParser().parse("2024-01-01 x\n    a  \(number) X\n    b\n")
        } throws: { error in
            switch (error as? LedgerError)?.withoutLocation {
            case .unreadableAmount, .invalidAmount: true
            default: false
            }
        }
    }

    /// A zero is held to the same places as any other number, since a
    /// rebuilt entry writes every one of them and has to read them back.
    @Test
    func `a zero at the last place a Decimal holds is rebuilt as text that reads`() throws {
        let entry = try #require(JournalParser().parse("2024-01-01 x\n    a  0E-128 X\n    b\n").transactions.first)
        let rebuilt = try Transaction(date: entry.date, description: "y", postings: entry.postings)
        let text = JournalSerializer().serialize(Journal(items: [.transaction(rebuilt)]))
        #expect(try JournalParser().parse(text).transactions.first?.postings == entry.postings)
    }
}
