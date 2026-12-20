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

    /// The pocket money line is the one a directive built in code with a
    /// type and a comment is written as, and it types the account as an
    /// expense, which its name alone would not.
    @Test
    func `the example's pocket money line is a type set in code`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let pocket = try #require(journal.accountDirective(named: "Pocket:Money"))
        let built = try AccountDirective(name: "Pocket:Money", type: .expense, comment: "spent as it comes")
        #expect(pocket == built)
        #expect(JournalSerializer().serialize(Journal(items: [.accountDirective(built)]))
            == "account Pocket:Money  ; type: X, spent as it comes")
        #expect(try Ledger(journal: journal).detailedType(of: "Pocket:Money") == .expense)
    }
}
