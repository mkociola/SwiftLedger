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

    /// Ten minutes are booked in hours, a sixth of one, balance at the two
    /// places the commodity line shows, and are written back in minutes.
    @Test
    func `the example converts a smaller unit and balances it at the commodity's places`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let entry = try #require(journal.transactions.first { $0.description == "Tidied the shed" })
        #expect(try entry.postings.map(\.amount) == [
            Amount(quantity: Decimal(10) / 60, commodity: "hrs"),
            Amount(quantity: #require(Decimal(string: "-0.17")), commodity: "hrs"),
        ])
        var edited = journal
        let rebuilt = try Transaction(
            date: entry.date, description: "Tidied the shed again", postings: entry.postings, balancedIn: journal,
        )
        let replaced = edited.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        #expect(JournalSerializer().serialize(edited).contains("\n    Time:Chores            10 min\n"))
    }
}
