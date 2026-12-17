import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's other name for a commodity. Each topic of the
/// example keeps its tests in a file of its own, so that changes made side by
/// side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// The jar's C$20.00 is booked in CAD, and a rebuilt entry writes CAD
    /// where the file wrote the alias.
    @Test
    func `the example converts an amount written with a commodity alias`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let entry = try #require(journal.transactions.first { $0.description == "Loonies for the jar" })
        #expect(entry.postings.map(\.amount) == [
            Amount(quantity: 20, commodity: "CAD"), Amount(quantity: -20, commodity: "CAD"),
        ])
        let rebuilt = try Transaction(date: entry.date, description: entry.description, postings: entry.postings)
        let replaced = journal.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        let text = JournalSerializer().serialize(journal)
        #expect(text.contains("    Assets:Jar             20.00 CAD\n"))
        #expect(!text.contains("Jar             C$"))
    }
}
