@testable import SwiftLedger
import Testing

/// The tests for the example's `type:` tags on its account declarations.
extension ExampleJournalTests {
    /// Petty cash is cash by its tag, written under the declaration, and
    /// checking and savings by theirs. The pound account declares nothing,
    /// and with cash declared, hledger no longer infers it from a name: it
    /// is an asset, by the `Assets` its name opens with.
    @Test
    func `the example's type tags declare its cash accounts`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.exampleText))
        for name in ["Assets:Checking", "Assets:Savings", "Assets:PettyCash"] {
            #expect(ledger.detailedType(of: name) == .cash, "\(name)")
        }
        #expect(ledger.detailedType(of: "Assets:PoundAccount") == .asset)
        #expect(ledger.accounts.first { $0.name == "Assets:PettyCash" }?.type == .asset)
    }
}
