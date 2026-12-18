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
}
