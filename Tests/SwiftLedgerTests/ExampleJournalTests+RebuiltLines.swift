import Foundation
@testable import SwiftLedger
import Testing

/// The tests for the lines of the example a rebuilt entry writes as the
/// file wrote them, without an amount. Each topic of the example keeps its
/// tests in a file of its own, so that changes made side by side add to
/// different files rather than all growing one past the length SwiftLint
/// allows.
extension ExampleJournalTests {
    /// `description`'s entry rebuilt as read, and the lines the journal
    /// then writes for it below its header.
    private static func rebuiltLines(of description: String) throws -> [String] {
        var journal = try JournalParser().parse(exampleText)
        let entry = try #require(journal.transactions.first { $0.description == description })
        let rebuilt = try Transaction(
            id: entry.id, date: entry.date, description: description, postings: entry.postings, balancedIn: journal,
        )
        let replaced = journal.replace(.transaction(entry), with: .transaction(rebuilt))
        #expect(replaced)
        let lines = JournalSerializer().serialize(journal).components(separatedBy: "\n")
        let header = try #require(lines.firstIndex(of: "\(entry.date) \(description)"))
        return Array(lines[(header + 1)...].prefix { !$0.isEmpty })
    }

    /// Twenty minutes are a third of an hour, which the elided line takes
    /// back, and rebuilt it is left without the amount again.
    @Test
    func `the example's line that takes a unit alias back stays elided when rebuilt`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let entry = try #require(journal.transactions.first { $0.description == "Swept the yard" })
        #expect(entry.postings.map(\.amount.quantity) == [Decimal(20) / 60, -(Decimal(20) / 60)])
        #expect(try Self.rebuiltLines(of: "Swept the yard") == [
            "    Time:Chores            20 min",
            "    Time:Budget",
        ])
    }

    /// The petty cash assignment is written as the assignment, not as the
    /// $50.00 it posts.
    @Test
    func `the example's balance assignment is written as one when rebuilt`() throws {
        #expect(try Self.rebuiltLines(of: "Top up the petty cash tin") == [
            "    Assets:PettyCash       = $50.00",
            "    Assets:Checking",
        ])
    }
}
