import Foundation
@testable import SwiftLedger
import Testing

/// A `\r` stranded inside a posting's line is read past as hledger reads
/// it, and the untouched entry is written back with it.
@Suite("stray carriage returns") struct StrayReturnTests {
    @Test(arguments: [
        "2024-01-01 Lunch\n    Expenses:Food    $5.00\r    ; note\n    Assets:Checking\n",
        "2024-01-01 Lunch\n    Expenses:Food    5.00\r$\n    Assets:Checking\n",
    ])
    func `an entry with a stray return reads and writes back as it came`(text: String) throws {
        let journal = try JournalParser().parse(text)
        let entry = try #require(journal.transactions.first)
        #expect(entry.description == "Lunch")
        let isPrefix = !text.contains("\r$")
        #expect(entry.postings.first?.amount == Amount(quantity: 5, commodity: "$", commodityIsPrefix: isPrefix))
        #expect(JournalSerializer().serialize(journal) == text)
    }
}
