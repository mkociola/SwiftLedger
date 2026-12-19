import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the example's other name for a commodity. Each topic of the
/// example keeps its tests in a file of its own, so that changes made side by
/// side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// The jar's C$20.00 is booked in CAD, and a rebuilt entry writes the
    /// alias back where the file wrote it.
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
        #expect(text.contains("    Assets:Jar             C$20.00\n"))
    }

    /// Ten minutes are booked in hours, a sixth of one, and balance at the
    /// two places the commodity line shows. The entry can be rebuilt and
    /// decoded, and is written back in minutes, which read back to the same
    /// sixth.
    @Test
    func `the example converts a smaller unit and balances it at the commodity's places`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let entry = try #require(journal.transactions.first { $0.description == "Tidied the shed" })
        #expect(try entry.postings.map(\.amount) == [
            Amount(quantity: Decimal(10) / 60, commodity: "hrs"),
            Amount(quantity: #require(Decimal(string: "-0.17")), commodity: "hrs"),
        ])
        let rebuilt = try Transaction(date: entry.date, description: "Tidied the shed again", postings: entry.postings)
        let decoded = try JSONDecoder().decode(Transaction.self, from: JSONEncoder().encode(rebuilt))
        #expect(decoded.postings == entry.postings)
        var edited = journal
        let replaced = edited.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        let text = JournalSerializer().serialize(edited)
        #expect(text.contains("    Time:Chores            10 min\n"))
        let reread = try JournalParser().parse(text)
        let again = try #require(reread.transactions.first { $0.description == "Tidied the shed again" })
        #expect(again.postings == entry.postings)
    }
}
