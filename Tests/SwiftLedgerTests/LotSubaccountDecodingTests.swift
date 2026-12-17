import Foundation
@testable import SwiftLedger
import Testing

/// A posting encoded before lot subaccounts were booked under their parent
/// holds the whole name and no lot, and decodes as the parser now reads it.
@Suite("decoding a lot subaccount") struct LotSubaccountDecodingTests {
    @Test
    func `a lot subaccount from older JSON is booked under its parent`() throws {
        let json = """
        {"accountName": "assets:stocks:{2026-01-10, $50}",
         "amount": {"quantity": 10, "commodity": "ABC", "commodityIsPrefix": false}}
        """
        let posting = try JSONDecoder().decode(Posting.self, from: Data(json.utf8))
        #expect(posting.accountName == "assets:stocks")
        #expect(posting.writtenAccountName == "assets:stocks:{2026-01-10, $50}")
        let date = try JournalDate(year: 2026, month: 1, day: 10)
        let cost = Amount(quantity: 50, commodity: "$", commodityIsPrefix: true)
        #expect(posting.costBasis == CostBasis(date: date, cost: cost))
    }
}
