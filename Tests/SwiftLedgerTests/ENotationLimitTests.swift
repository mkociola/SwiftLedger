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
}
