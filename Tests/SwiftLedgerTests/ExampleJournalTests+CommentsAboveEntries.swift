@testable import SwiftLedger
import Testing

/// The tests for the example's comment lines above an entry. Each topic of the
/// example keeps its tests in a file of its own, so that changes made side by
/// side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// The parking entry's note sits directly above it, so it is the entry's,
    /// as hledger 2.0 prints it: removing the entry takes the note too, and
    /// putting the entry back puts the note back. The paragraph above the
    /// note ends in a blank line, so it is no entry's and stays.
    @Test
    func `the example's parking note belongs to its entry`() throws {
        let original = try JournalParser().parse(Self.exampleText)
        let parking = try #require(original.transactions.first { $0.description == "Parking at the station" })
        #expect(parking.precedingComments == ["# Paid at the barrier, receipt in the glovebox."])

        var journal = original
        let removedEntry = journal.remove(.transaction(parking))
        #expect(removedEntry)
        let removed = JournalSerializer().serialize(journal)
        #expect(!removed.contains("glovebox"))
        #expect(removed.contains("; paragraph above ends in a blank line, so it belongs to no entry."))

        journal.append(.transaction(parking))
        #expect(JournalSerializer().serialize(journal).hasSuffix(
            "# Paid at the barrier, receipt in the glovebox.\n" + (parking.sourceText ?? ""),
        ))
    }
}
