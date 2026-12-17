import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 reads `apply year` as a block that nests and ends at `end
/// apply year`, where SwiftLedger passed over it. The conformance corpus pins
/// the dates; these pin where an unmatched end is refused, and that an entry
/// rebuilt inside a block is written back to the date it had (issue #151).
@Suite("apply year blocks") struct ApplyYearTests {
    static let journal = """
    Y 2009
    apply year 2010

    1/31 Rent
        Expenses:Rent      $1.00
        Assets:Checking

    end apply year

    2/28 Rent
        Expenses:Rent      $1.00
        Assets:Checking

    """

    @Test
    func `a block sets the year until its end line`() throws {
        let dates = try JournalParser().parse(Self.journal).transactions.map(\.date)
        #expect(try dates == [JournalDate(year: 2010, month: 1, day: 31), JournalDate(year: 2009, month: 2, day: 28)])
    }

    @Test
    func `an end line with no block open is refused at its line`() {
        #expect {
            try JournalParser().parse(Self.journal + "end apply year\n")
        } throws: { error in
            guard let error = error as? LedgerError, error.line == 13 else { return false }
            if case .unreadableDirective = error.withoutLocation { return true }
            return false
        }
    }

    @Test
    func `an entry rebuilt inside a block keeps its date`() throws {
        var journal = try JournalParser().parse(Self.journal)
        for old in journal.transactions {
            let rebuilt = try Transaction(
                id: old.id, date: old.date, description: old.description, postings: old.postings,
            )
            let replaced = journal.replace(.transaction(old), with: .transaction(rebuilt))
            #expect(replaced)
        }
        let reread = try JournalParser().parse(JournalSerializer().serialize(journal))
        #expect(reread.transactions.map(\.date) == journal.transactions.map(\.date))
    }
}
