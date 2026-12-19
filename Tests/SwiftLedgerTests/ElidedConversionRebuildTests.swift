import Foundation
@testable import SwiftLedger
import Testing

/// A line an entry elides in two commodities is written with no amount
/// again when the entry is rebuilt: its two amounts written out would be
/// conversion postings beside a cost, which hledger 2.0 reads apart from
/// the cost and refuses.
@Suite("an elided line in two commodities stays elided") struct ElidedConversionRebuildTests {
    @Test
    func `a rebuilt entry writes the conversion line with no amount`() throws {
        let text = """
        2024-01-15 exchange
            equity:conversion  -$69
            assets:cash  $8 @ 0.9 EUR
            equity:conversion

        """
        var journal = try JournalParser().parse(text)
        let entry = try #require(journal.transactions.first)
        let renamed = try Transaction(date: entry.date, description: "renamed", postings: entry.postings)
        #expect(try journal.replace(.transaction(entry), with: .transaction(renamed)))
        let written = JournalSerializer().serialize(journal)
        #expect(written.hasSuffix("    equity:conversion\n"))
        #expect(try JournalParser().parse(written).transactions.first?.postings == entry.postings)
    }
}
