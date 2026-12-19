import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's digit group marks.
extension ExampleJournalTests {
    /// The apostrophe groups the francs and never divides them, and an entry
    /// rebuilt in francs is written with it, since a rebuilt amount is written
    /// in the style the file writes the commodity in.
    @Test
    func `the example groups francs with an apostrophe and keeps it on a rebuild`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let bicycle = try #require(journal.transactions.first { $0.description == "Bicycle from a shop in Zurich" })
        #expect(bicycle.postings.map(\.amount.quantity) == [1250, -1250])
        #expect(journal.commodityFormats["CHF"]?.groupMark == "'")

        let renamed = try Transaction(
            id: bicycle.id, date: bicycle.date, description: "Bicycle from a shop in Zurich (revised)",
            postings: bicycle.postings,
        )
        let replaced = journal.replace(.transaction(bicycle), with: .transaction(renamed))
        #expect(replaced)

        let lines = JournalSerializer().serialize(journal).components(separatedBy: "\n")
        let header = try #require(lines.firstIndex(of: "2024-03-14 Bicycle from a shop in Zurich (revised)"))
        #expect(Array(lines[(header + 1) ... (header + 2)]) == [
            "    Expenses:Transport     CHF 1'250.00",
            "    Assets:SwissAccount    -CHF 1'250.00",
        ])
    }

    /// E notation and a no-break space between digits are both a number to
    /// hledger 2.0, so the points balance.
    @Test
    func `the example writes points in E notation and with a no-break space`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let points = try #require(journal.transactions.first {
            $0.description == "Loyalty points from the bicycle shop"
        })
        #expect(points.postings.map(\.amount.quantity) == [1500, -1500])
    }
}
