import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 reads `every 0th day` and `every 32nd day` and stops only
/// when it works out the periods, so a rule naming one loads and fails as a
/// check.
@Suite("an assert rule on a day no month has") struct AssertRuleUnevaluableTests {
    @Test(arguments: ["every 0th day", "every 32nd day"])
    func `the rule loads and fails as a check`(period: String) throws {
        let text = "assert none \(period)  assets:cash\n\n2026-01-02 x\n    assets:cash  1\n    equity:other\n"
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let today = try JournalDate(year: 2026, month: 6, day: 1)
        #expect(ledger.checkAssertRules(today: today).count == 1)
    }
}
