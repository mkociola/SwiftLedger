@testable import SwiftLedger
import Testing

/// Kept in a file of its own: `ExampleJournalTests.swift` is at the length
/// SwiftLint allows a file, so a new example test goes beside it rather than
/// into it.
extension ExampleJournalTests {
    /// The slash date, the dotted date and the secondary date without a year
    /// are all entries, and each is dated as hledger dates it. Read the way
    /// the parser once read them, the first two were directives and the third
    /// refused the file.
    @Test
    func `the example's dates written other ways are read as hledger reads them`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let dates = ["Taxi from the station", "Bus ticket", "Train ticket, charged the next day"].map { payee in
            journal.transactions.first { $0.description == payee }.map { [$0.date, $0.auxDate] }
        }
        #expect(try dates == [
            [JournalDate(year: 2024, month: 3, day: 4), nil],
            [JournalDate(year: 2024, month: 3, day: 6), nil],
            [JournalDate(year: 2024, month: 3, day: 7), JournalDate(year: 2024, month: 3, day: 8)],
        ])
    }

    /// The year of the time capsule's secondary date has five digits, and
    /// rebuilt, the entry is written with all of them. The example stays at a
    /// year `date(timeZone:)` can turn into a `Date`, so that an app can load
    /// it, and `DateFormatTests` has the years past 32 bits.
    @Test
    func `the example's far future year is written back whole`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let capsule = try #require(journal.transactions.first { $0.description.hasPrefix("Time capsule") })
        #expect(try capsule.auxDate == JournalDate(year: 12024, month: 3, day: 10))
        let rebuilt = try Transaction(
            id: capsule.id, date: capsule.date, auxDate: capsule.auxDate, description: "Time capsule",
            postings: capsule.postings,
        )
        let replaced = journal.replace(.transaction(capsule), with: .transaction(rebuilt))
        #expect(replaced)
        #expect(JournalSerializer().serialize(journal).contains("\n2024-03-10=12024-03-10 Time capsule\n"))
    }

    /// The parking entry leaves out its year and takes the block's, and
    /// rebuilt, it is written with the year in full.
    @Test
    func `the example's apply year block dates the entry inside it`() throws {
        var journal = try JournalParser().parse(Self.exampleText)
        let parking = try #require(journal.transactions.first { $0.description == "Parking at the station" })
        #expect(try parking.date == JournalDate(year: 2024, month: 3, day: 8))
        let rebuilt = try Transaction(
            id: parking.id, date: parking.date, description: parking.description, postings: parking.postings,
        )
        let replaced = journal.replace(.transaction(parking), with: .transaction(rebuilt))
        #expect(replaced)
        #expect(JournalSerializer().serialize(journal).contains("\n2024-03-08 Parking at the station\n"))
    }

    /// A `!apply year` line opens the same block, and the line is written
    /// back with its `!`.
    @Test
    func `the example's prefixed apply year line dates the entry inside it`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let toll = try #require(journal.transactions.first { $0.description == "Toll on the bridge" })
        #expect(try toll.date == JournalDate(year: 2024, month: 3, day: 9))
        #expect(try JournalSerializer().serialize(journal) == Self.exampleText)
    }
}
