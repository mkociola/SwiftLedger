import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 applies the aliases to the name a line writes and puts the
/// `apply account` parents in front after, and drops one colon after a
/// parent. The conformance corpus pins the reading; these pin that a rebuilt
/// entry still writes names the next parse books the same way (issue #151).
@Suite("aliases before apply account") struct AliasOrderTests {
    static let journal = """
    apply account Expenses:
    alias cab = Transport

    2024-01-01 Taxi
        cab                $15.00
        Food

    end aliases
    end apply account
    """

    @Test
    func `the alias rewrites the written name before the parent goes on`() throws {
        let taxi = try #require(JournalParser().parse(Self.journal).transactions.first)
        #expect(taxi.postings.map(\.accountName) == ["Expenses:Transport", "Expenses:Food"])
        #expect(taxi.postings.map(\.writtenAccountName) == ["cab", "Food"])
    }

    @Test
    func `a rebuilt entry and one built in code write names that book the same accounts`() throws {
        var journal = try JournalParser().parse(Self.journal)
        let taxi = try #require(journal.transactions.first)
        let dollars = { (quantity: Decimal) in Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true) }
        let replacement = try Transaction(
            id: taxi.id, date: taxi.date, description: taxi.description,
            postings: [taxi.postings[0], Posting(accountName: "Expenses:Food", amount: dollars(-15))],
        )
        let replaced = journal.replace(.transaction(taxi), with: .transaction(replacement))
        #expect(replaced)
        let text = JournalSerializer().serialize(journal)
        #expect(text.contains("    cab "))
        #expect(text.contains("    Food "))
        let reread = try #require(JournalParser().parse(text).transactions.first)
        #expect(reread.postings.map(\.accountName) == ["Expenses:Transport", "Expenses:Food"])
    }
}
