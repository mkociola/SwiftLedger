import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's parenthesised posting with no amount.
extension ExampleJournalTests {
    /// The reserve line left its amount off, so it reads as a zero in no
    /// commodity, as hledger reads it, and a rebuilt entry writes it `0`
    /// rather than `$0.00`.
    @Test
    func `the example's elided parenthesised posting is a zero in no commodity`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let review = try #require(journal.transactions.first { $0.description == "Reserve reviewed, nothing moved" })
        #expect(review.postings.map(\.amount) == [Amount(quantity: 0, commodity: "")])

        let renamed = try Transaction(
            id: review.id, date: review.date, description: "Reserve reviewed again", postings: review.postings,
        )
        let replaced = journal.replace(.transaction(review), with: .transaction(renamed))
        #expect(replaced)
        let lines = JournalSerializer().serialize(journal).components(separatedBy: "\n")
        let header = try #require(lines.firstIndex(of: "2024-03-02 Reserve reviewed again"))
        #expect(lines[header + 1].hasPrefix("    (Reserve:Capital)"))
        #expect(lines[header + 1].hasSuffix(" 0"))
    }
}
