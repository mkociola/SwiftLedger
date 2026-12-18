import Foundation
@testable import SwiftLedger
import Testing

extension [Posting] {
    /// These postings as an editor hands them back that builds each one
    /// afresh: none marked as a line the file left without an amount, so a
    /// rebuilt entry writes every amount out.
    var writtenOut: [Posting] {
        map { posting in
            var copy = posting
            copy.isElided = false
            return copy
        }
    }
}

/// An entry edited through `LedgerManager` that keeps a posting whose
/// amount the file left out, or that a balance assignment computes, writes
/// the line as the file wrote it, so hledger 2.0 reads the saved file as
/// SwiftLedger does: an inferred amount written out may hold more digits
/// than the entry balances at, and an assignment written as an amount no
/// longer follows the entries above it. Each saved text below was read
/// with `hledger print -x` and `hledger bal`, which give the postings and
/// balances the manager holds.
@Suite("a rebuilt entry leaves out the amounts the file left out") struct ElidedRebuildTests {
    /// `entry` of `manager` replaced by itself under another description,
    /// and the journal as it is then saved.
    static func renamed(_ description: String, in manager: LedgerManager) throws -> String {
        let entry = try #require(manager.currentJournal.transactions.first { $0.description == description })
        let rebuilt = try Transaction(
            id: entry.id, date: entry.date, description: description + ", renamed", postings: entry.postings,
            balancedIn: manager.currentJournal,
        )
        #expect(try manager.replace(.transaction(entry), with: .transaction(rebuilt)))
        return JournalSerializer().serialize(manager.currentJournal)
    }

    /// Ten minutes are a sixth of an hour, which the elided line takes
    /// back in full, 38 digits of it. Written out, hledger refuses the
    /// entry as unbalanced.
    @Test
    func `the remainder of a unit alias stays elided`() throws {
        let text = "commodity 1.00 hrs  ; alias: 60 min\n\n2024-03-20 Shed\n    Time:Chores  10 min\n    Time:Budget\n"
        let manager = try ManagerRereadTests.manager(text)
        let saved = try Self.renamed("Shed", in: manager)
        #expect(saved.hasSuffix("2024-03-20 Shed, renamed\n    Time:Chores  10 min\n    Time:Budget\n"))
        #expect(try JournalParser().parse(saved).transactions.map(\.postings) == manager.transactions().map(\.postings))
    }

    /// The line is left without its amount while the next parse fills in
    /// the amount it holds. Here the edit takes the cost off the euros, so
    /// the entry balances as an exchange and an elided line would take the
    /// euros back: every amount is written.
    @Test
    func `an elided line the edit would fill otherwise is written out`() throws {
        let text = "2024-01-01 fx\n    assets:euros  10 EUR @ $1.10\n    assets:cash\n"
        let manager = try ManagerRereadTests.manager(text)
        let entry = try #require(manager.currentJournal.transactions.first)
        let euros = Posting(accountName: "assets:euros", amount: entry.postings[0].amount)
        let rebuilt = try Transaction(id: entry.id, date: entry.date, description: "fx", postings: [
            euros, entry.postings[1],
        ])
        #expect(try manager.replace(.transaction(entry), with: .transaction(rebuilt)))
        let saved = JournalSerializer().serialize(manager.currentJournal)
        #expect(saved.contains("assets:euros  10 EUR\n"))
        #expect(saved.hasSuffix("11.00\n"))
    }

    /// An assignment is written as the assignment, so an entry added above
    /// it afterwards still changes what it posts, here and in hledger.
    @Test
    func `a balance assignment is written as the assignment alone`() throws {
        let text = "2024-01-01 open\n    Assets:Bank    $10.00\n    Equity\n\n"
            + "2024-01-03 adj\n    Assets:Bank    = $50.00  ; counted\n    Equity\n"
        let manager = try ManagerRereadTests.manager(text)
        let saved = try Self.renamed("adj", in: manager)
        #expect(saved.hasSuffix("2024-01-03 adj, renamed\n    Assets:Bank    = $50.00  ; counted\n    Equity\n"))
        #expect(manager.balance(for: "Equity").map(\.quantity) == [-50])
        let dollars = { Amount(quantity: $0, commodity: "$", commodityIsPrefix: true) }
        try manager.add(.transaction(Transaction(
            date: JournalDate(year: 2024, month: 1, day: 2), description: "spend",
            postings: [
                Posting(accountName: "Assets:Bank", amount: dollars(-5)),
                Posting(accountName: "Expenses", amount: dollars(5)),
            ],
        )))
        let adjusted = try #require(manager.currentJournal.transactions.first { $0.description.hasPrefix("adj") })
        #expect(adjusted.postings.map(\.amount.quantity) == [45, -45])
    }

    /// An assignment that clears another commodity is read as a posting in
    /// each, and written as the one line again, with the comment the first
    /// of them took and the cost the line wrote after its balance.
    @Test(arguments: [
        "    a  == 3 EUR  ; cleared\n    b\n",
        "    a  = 3 EUR @ $2.00  ; bought\n    b\n",
    ])
    func `an assignment read as several postings is written as its one line`(lines: String) throws {
        let text = "2024-01-01 open\n    a  $2.00\n    a  1 EUR\n    c\n\n2024-01-02 set\n" + lines
        let manager = try ManagerRereadTests.manager(text)
        #expect(try Self.renamed("set", in: manager).hasSuffix("2024-01-02 set, renamed\n" + lines))
    }

    /// JSON written before a posting recorded that an assignment computed
    /// it still decodes, as a posting holding a written amount.
    @Test
    func `a posting encoded without the assignment mark decodes`() throws {
        let entry = try #require(JournalParser().parse("2024-01-01 x\n    a  = $5\n    b\n").transactions.first)
        #expect(entry.postings.map(\.isAssigned) == [true, false])
        #expect(entry.postings.map(\.isElided) == [false, true])
        let data = try JSONEncoder().encode(entry.postings[0])
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object.removeValue(forKey: "isAssigned") as? Bool == true)
        let decoded = try JSONDecoder().decode(Posting.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(!decoded.isAssigned)
        #expect(try JSONDecoder().decode(Posting.self, from: data) == entry.postings[0])
    }

    /// A removed assignment put back lands at the end of the file, below
    /// an entry of the same day it stood above, and there it assigns
    /// another amount. That is the file's reading and hledger's, so the
    /// undo goes through and the ledger holds what the file reads.
    @Test
    func `an assignment put back below a same-day entry assigns what it finds there`() throws {
        let text = "2024-01-01 open\n    Assets:Bank    $10.00\n    Equity\n\n"
            + "2024-01-03 adj\n    Assets:Bank    = $50.00\n    Equity\n\n"
            + "2024-01-03 spend\n    Assets:Bank    $-5.00\n    Expenses\n"
        let manager = try ManagerRereadTests.manager(text)
        let entry = try #require(manager.currentJournal.transactions.first { $0.description == "adj" })
        #expect(entry.postings.map(\.amount.quantity) == [40, -40])
        #expect(try manager.remove(.transaction(entry)))
        try manager.add(.transaction(entry))
        let back = try #require(manager.currentJournal.transactions.last)
        #expect(back.id == entry.id)
        #expect(back.postings.map(\.amount.quantity) == [45, -45])
        #expect(manager.balance(for: "Assets:Bank").map(\.quantity) == [50])
    }

    /// The amounts a file writes are still compared: an entry whose
    /// written amount the place it lands would read as another is refused.
    @Test
    func `a written amount beside an assignment is still compared`() throws {
        let read = try #require(JournalParser().parse("2024-01-01 x\n    a  = $5\n    b  $-5\n").transactions.first)
        let other = try #require(JournalParser().parse("2024-01-01 x\n    a  = $6\n    b  $-6\n").transactions.first)
        #expect(!read.readsLike(other))
        #expect(read.readsLike(read))
    }
}
