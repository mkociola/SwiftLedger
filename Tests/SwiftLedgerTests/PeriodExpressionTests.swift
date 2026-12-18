import Foundation
@testable import SwiftLedger
import Testing

/// Period expressions and smart dates read as hledger 2.0 reads them, each
/// span here the one `hledger bal -p` reported with `--today 2026-12-17`, a
/// Thursday. An open end is left blank.
@Suite("period expressions") struct PeriodExpressionTests {
    private static let today = JournalDate(Date(timeIntervalSince1970: 1_797_508_800)) // 2026-12-17

    @Test(arguments: [
        ("2009", "2009-01-01..2010-01-01"), ("2009/1", "2009-01-01..2009-02-01"),
        ("2009/1/1", "2009-01-01..2009-01-02"), ("2009q1", "2009-01-01..2009-04-01"),
        ("q4", "2026-10-01..2027-01-01"), ("this month", "2026-12-01..2027-01-01"),
        ("thismonth", "2026-12-01..2027-01-01"), ("last month", "2026-11-01..2026-12-01"),
        ("next quarter", "2027-01-01..2027-04-01"), ("from 2009/1/1 to 2009/4/1", "2009-01-01..2009-04-01"),
        ("jan-apr", "2026-01-01..2026-04-01"), ("2026..13", "2026-01-01..2026-12-13"),
        ("this year to 4/1", "2026-01-01..2026-04-01"), ("yesterday", "2026-12-16..2026-12-17"),
        ("last tuesday", "2026-12-15..2026-12-16"), ("this tuesday", "2026-12-22..2026-12-23"),
        ("last february", "2026-02-01..2026-03-01"), ("next february", "2027-02-01..2027-03-01"),
        ("in 3 days", "2026-12-20..2026-12-21"), ("3 weeks ahead", "2027-01-04..2027-01-11"),
        ("2 months ago", "2026-10-01..2026-11-01"), ("21", "2026-12-21..2026-12-22"),
        ("october", "2026-10-01..2026-11-01"), ("10/1", "2026-10-01..2026-10-02"),
        ("20181201", "2018-12-01..2018-12-02"), ("201812", "2018-12-01..2019-01-01"),
        ("2004.9.1", "2004-09-01..2004-09-02"), ("last week", "2026-12-07..2026-12-14"),
        ("2009/1/1to2009/1/5", "2009-01-01..2009-01-05"), ("in 2009", "2009-01-01..2010-01-01"),
        ("from -7 days", "2026-12-10.."), ("-7 days..", "2026-12-10.."), ("-2 weeks..", "2026-11-30.."),
        ("..-7 days", "..2026-12-10"), ("-1 month", "..2027-01-01"), ("to 2009", "..2009-01-01"),
        ("2009-", "2009-01-01.."), ("since 2009/1", "2009-01-01.."),
        ("2026 - 13", "2026-01-01..2026-12-13"), ("2026 -13", "2026-01-01..2026-12-13"),
        ("2026- 13", "2026-01-01..2026-12-13"), ("until 2009", "..2009-01-01"), ("until2009", "..2009-01-01"),
        ("2/29", "2026-02-28..2026-03-01"), ("2/29 - 3/2", "2026-02-28..2026-03-02"),
    ] as [(String, String)])
    func `a period expression spans what hledger 2.0 reads`(text: String, span: String) throws {
        let period = try #require(PeriodExpression(text))
        let dates = try period.span(today: Self.today)
        #expect(span == "\(dates.start?.description ?? "")..\(dates.end?.description ?? "")")
    }

    /// hledger refuses each: a month the calendar does not have, a day number
    /// straight after a dash, two dates with only a space between them, an
    /// open end after `to`, `until` between two dates, and a word that is no
    /// date.
    @Test(arguments: [
        "2026-13", "2026-01-05-13", "2026-12-15--2026-12-17", "2009-01-15 2009-02-01", "2009 to",
        "2009 until 2010", "x",
    ])
    func `a period hledger cannot read is refused`(text: String) {
        #expect(PeriodExpression(text) == nil)
    }

    /// An interval cuts a span into periods; a start taken from the journal
    /// moves back to the interval's boundary, a written one does not, and
    /// the last period runs to a whole interval.
    @Test
    func `an interval cuts a span as hledger bal does`() throws {
        let weekly = try #require(PeriodExpression("weekly")?.interval)
        let periods = try PeriodExpression.periods(
            of: weekly, from: JournalDate(year: 2026, month: 1, day: 14),
            to: JournalDate(year: 2026, month: 1, day: 27), adjustingStart: true,
        )
        #expect(periods.map(\.start.description) == ["2026-01-12", "2026-01-19", "2026-01-26"])
        #expect(periods.last?.end.description == "2026-02-02")
        let monthly = try #require(PeriodExpression("monthly from 2026-01-15")?.interval)
        let written = try PeriodExpression.periods(
            of: monthly, from: JournalDate(year: 2026, month: 1, day: 15),
            to: JournalDate(year: 2026, month: 3, day: 20), adjustingStart: false,
        )
        #expect(written.map(\.start.description) == ["2026-01-15", "2026-02-15", "2026-03-15"])
        #expect(PeriodExpression("every 2 weeks in 2026")?.interval == .init(unit: .week, count: 2))
        #expect(PeriodExpression("bimonthly")?.interval == .init(unit: .month, count: 2))
    }

    /// A day of the month the current month is short of is its last day, as
    /// hledger 2.0 reads `31` in November.
    @Test
    func `a day past the month's end is its last day`() throws {
        let november = try JournalDate(year: 2026, month: 11, day: 15)
        let dates = try #require(PeriodExpression("31")).span(today: november)
        #expect(dates.start?.description == "2026-11-30")
    }
}
