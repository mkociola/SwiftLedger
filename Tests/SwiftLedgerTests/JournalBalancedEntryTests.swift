import Foundation
@testable import SwiftLedger
import Testing

/// An entry rebuilt for an edit balances by what its journal declares when
/// it is built with `balancedIn:`, as the parser balanced it on load, so
/// every entry hledger 2.0 reads can be rebuilt and replaced.
@Suite("building an entry for a journal") struct JournalBalancedEntryTests {
    /// Each journal's last entry needs a declaration to balance: a Gain
    /// account, a commodity tagged `lots:`, a liability holding a short lot,
    /// or a Gain account beside a fee.
    static let journals = [
        "account equity:realized  ; type:G\n\n2024-01-01 buy\n    assets:stocks  10 ABC {$50}\n"
            + "    assets:cash  -$500\n\n2024-02-01 sell\n    assets:stocks  -10 ABC {$50} @ $60\n"
            + "    assets:cash  $600\n    equity:realized  $-100\n",
        "commodity ABC  ; lots:\n\n2024-01-01 buy\n    assets:stocks  10 ABC @ $50\n    assets:cash  -$500\n\n"
            + "2024-02-01 sell\n    assets:stocks  -10 ABC @ $60\n    assets:cash  $600\n    revenues:gain  -$100\n",
        "account short  ; type:L\n\n2024-01-01 open\n    short  -10 ABC {$50}\n    assets:cash  $500\n\n"
            + "2024-02-01 cover\n    short  10 ABC {$50}\n    assets:cash  -$400\n    income:gains\n",
        "account income:trading  ; type: G\n\n2024-01-01 buy\n    assets:stocks  10 ABC {$50}\n"
            + "    assets:cash  -$500\n\n2024-02-01 sell\n    assets:stocks  -10 ABC {$50} @ $60\n"
            + "    assets:cash  $595\n    expenses:fees  $5\n    income:trading  $-100\n",
    ]

    @Test(arguments: journals)
    func `an entry rebuilt for its journal balances as it loaded`(text: String) throws {
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let entry = try #require(manager.currentJournal.transactions.last)
        let rebuilt = try Transaction(
            date: entry.date, description: "edited", postings: entry.postings, balancedIn: manager.currentJournal,
        )
        #expect(try manager.replace(.transaction(entry), with: .transaction(rebuilt)))
        let verdict = Transaction.balance(of: entry.postings, in: manager.currentJournal).real
        if case .unbalanced = verdict { Issue.record("\(verdict)") }
    }
}
