@testable import SwiftLedger
import Testing

/// The tests for the example's posting with a status of its own. Each topic of
/// the example keeps its tests in a file of its own, so that changes made side
/// by side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// The card payment marks each posting with no space after the marker,
    /// and each marker is still the posting's status, as hledger reads it
    /// (issue #67), rather than the first character of the account name.
    @Test
    func `the example's card payment marks each posting's status`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let payment = try #require(journal.transactions.first { $0.description == "Paid the card early" })
        #expect(payment.status == .unmarked)
        #expect(payment.postings.map(\.status) == [.cleared, .pending])
        #expect(payment.postings.map(\.accountName) == ["Liabilities:CreditCard", "Assets:Checking"])
    }
}
