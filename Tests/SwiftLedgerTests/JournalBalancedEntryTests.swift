import Foundation
@testable import SwiftLedger
import Testing

/// An entry rebuilt for an edit balances by what its journal declares when
/// it is built with `balancedIn:`, as the parser balanced it on load, so
/// every entry hledger 2.0 reads can be rebuilt and replaced.
@Suite("building an entry for a journal") struct JournalBalancedEntryTests {
    /// Each journal's last entry needs a declaration to balance: a Gain
    /// account, a commodity tagged `lots:`, a liability holding a short lot,
    /// or a Gain account beside a fee; or minutes under a unit alias, which
    /// balance against hours at the places the hour shows and are written
    /// back in minutes, with the cost the file wrote per minute; or a lot
    /// subaccount, beside an amount it gives no lot or a lot it completes, or
    /// assigned an amount, which it gives no lot either.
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
        "commodity 1.00 hrs  ; alias: 60 min\n\n2024-01-01 t\n    a  100 min\n    b  -1.67 hrs\n",
        "commodity 1.0 hrs  ; alias: 60 min\n\n2024-01-01 t\n    a  10 min\n    b  -0.2 hrs\n",
        "commodity 1.00 hrs  ; alias: 60 min\n\n2026-01-13 x\n    time:billed  60 min {$1}\n    assets:cash\n",
        "commodity 1.00 hrs  ; alias: 60 min\n\n2026-01-13 x\n    time:billed  10 min {{$10}}\n"
            + "    assets:cash  -$10\n",
        "commodity 1.00 hrs  ; alias: 60 min\n\n2026-01-13 x\n    time:billed  60 min @ $1\n    assets:cash\n",
        "2024-01-10 t\n    a:{2024-01-10, $50}\n    b  -$500\n",
        "2024-01-10 t\n    a:{2024-01-10, $50}  10 ABC {\"y\"}\n    b\n",
        "2024-01-10 t\n    a:{2024-01-10, $50}  = 10 ABC\n    b  -$500\n",
        "2024-01-10 t\n    [a:{2024-01-10, $50.5}]  = 10 ABC\n    [assets:cash]  -$500\n",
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
        let saved = try JournalParser().parse(JournalSerializer().serialize(manager.currentJournal))
        #expect(saved.transactions.last?.postings == entry.postings)
        let journal = manager.currentJournal
        let verdict = Transaction.balance(of: entry.postings, formats: journal.commodityFormats, in: journal).real
        if case .unbalanced = verdict { Issue.record("\(verdict)") }
    }

    /// In a disposal, hledger 2.0 reads a written amount on a posting to no
    /// asset, liability or equity account as the gain, so the zero such a
    /// posting holds when it wrote none, an elided fee or an elided gain, is
    /// written with none again, however the posting was rebuilt.
    @Test(arguments: [
        "2024-01-01 buy\n    assets:stocks  10 ABC {$50}\n    assets:cash  -$500\n\n2024-02-01 sell\n"
            + "    assets:stocks  -10 ABC {$50} @ $60\n    expenses:fees\n    assets:cash  $600\n",
        "account income:gains  ; type: G\n\n2024-01-01 buy\n    assets:stocks  10 ABC {$50}\n"
            + "    assets:cash  -$500\n\n2024-02-01 sell\n    assets:stocks  -10 ABC {$50} @ $60\n"
            + "    assets:cash  $600\n    income:gains\n",
    ])
    func `a disposal's zero on a gain candidate is written with no amount`(text: String) throws {
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let entry = try #require(manager.currentJournal.transactions.last)
        let postings = entry.postings.map { posting in
            Posting(
                accountName: posting.accountName, amount: posting.amount, price: posting.price,
                costBasis: posting.costBasis,
            )
        }
        let rebuilt = try Transaction(
            date: entry.date, description: "edited", postings: postings, balancedIn: manager.currentJournal,
        )
        #expect(try manager.replace(.transaction(entry), with: .transaction(rebuilt)))
        let written = JournalSerializer().serialize(manager.currentJournal)
        let zero = try #require(entry.postings.first { $0.amount.isZero })
        #expect(written.hasSuffix("\n    \(zero.accountName)\n") || written.contains("\n    \(zero.accountName)\n    "))
    }

    /// A short lot in an account declared a liability weighs in at its cost.
    @Test
    func `a short lot in a declared liability weighs in at its cost`() throws {
        let text = "account broker:margin  ; type: L\n\n2024-01-01 short\n    broker:margin  -10 ABC {$50}\n"
            + "    assets:cash  $500\n"
        let journal = try JournalParser().parse(text)
        let entry = try #require(journal.transactions.first)
        let cost = Amount(quantity: -500, commodity: "$", commodityIsPrefix: true)
        #expect(entry.postings[0].balancingAmount(in: journal) == cost)
        #expect(Transaction.balance(of: entry.postings, in: journal).real == .balanced)
    }
}
