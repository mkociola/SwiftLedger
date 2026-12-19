import Foundation
@testable import SwiftLedger
import Testing

/// Report intervals on a custom day cut a span as hledger 2.0 cuts it. Each
/// row's boundaries are the ones `hledger bal -p EXPR -E -O json` reported
/// for a journal whose entries span the dates before the colon; the last
/// boundary is where the last period ends.
@Suite("custom report intervals") struct CustomIntervalTests {
    @Test(arguments: [
        ("every 15th day", "2026-01-03..2026-04-12: 2026-01-15 2026-02-15 2026-03-15 2026-04-15"),
        ("every 15th day", "2026-01-16..2026-03-21: 2026-02-15 2026-03-15 2026-04-15"),
        ("every 15th day from 2026-01-16", "2026-01-01..2026-03-21: 2026-02-15 2026-03-15 2026-04-15"),
        ("every tue", "2026-01-05..2026-01-26: 2025-12-30 2026-01-06 2026-01-13 2026-01-20 2026-01-27"),
        ("every tue from 2026-01-07", "2026-01-01..2026-01-26: 2026-01-06 2026-01-13 2026-01-20 2026-01-27"),
        ("every 2nd day of week", "2026-01-03..2026-01-21: 2025-12-30 2026-01-06 2026-01-13 2026-01-20 2026-01-27"),
        (
            "every 0th day of week",
            "2026-01-01..2026-01-21: 2025-12-21 2025-12-28 2026-01-04 2026-01-11 2026-01-18 2026-01-25",
        ),
        ("every 9th day of week", "2026-01-01..2026-01-21: 2025-12-30 2026-01-06 2026-01-13 2026-01-20 2026-01-27"),
        ("every 2nd monday", "2026-01-11..2026-03-26: 2025-12-08 2026-01-12 2026-02-09 2026-03-09 2026-04-13"),
        ("every 2nd monday", "2026-01-13..2026-03-26: 2026-01-12 2026-02-09 2026-03-09 2026-04-13"),
        ("every 2nd monday from 2026-01-13", "2026-01-01..2026-03-26: 2026-02-09 2026-03-09 2026-04-13"),
        ("every 2nd tuesday of month", "2026-01-01..2026-03-02: 2025-12-09 2026-01-13 2026-02-10 2026-03-10"),
        (
            "every 5th wednesday",
            "2026-01-01..2026-06-02: 2025-12-31 2026-02-04 2026-03-04 2026-04-01 2026-04-29 2026-06-03",
        ),
        ("every 5th wednesday", "2026-02-05..2026-06-02: 2026-02-04 2026-04-01 2026-04-29 2026-06-03"),
        ("every 5th wednesday from 2026-01-08", "2026-01-01..2026-06-02: 2026-03-04 2026-04-29 2026-06-03"),
        ("every 6th monday", "2026-01-01..2026-06-02: 2026-01-05 2026-03-09 2026-04-06 2026-05-11 2026-06-08"),
        ("every 6th monday from 2026-01-01", "2026-01-01..2026-06-02: 2026-03-09 2026-05-11 2026-06-08"),
        (
            "every 0th monday",
            "2026-01-01..2026-04-02: 2025-11-24 2025-12-29 2026-01-26 2026-02-23 2026-03-30 2026-04-27",
        ),
        ("every 11/05", "2026-01-03..2026-04-12:"),
        ("every 11/05", "2026-11-06..2028-03-21: 2027-11-05 2028-11-05"),
        ("every 11-05 of year from 2026-11-04", "2026-01-01..2028-03-21: 2026-11-05 2027-11-05 2028-11-05"),
        ("every 5th November", "2026-01-01..2027-06-02: 2026-11-05 2027-11-05"),
        ("every Nov 5th", "2026-01-01..2027-06-02: 2026-11-05 2027-11-05"),
        ("every dec 31st", "2026-01-01..2027-06-02: 2026-12-31 2027-12-31"),
        ("every 2nd day of month", "2026-01-03..2026-04-12: 2026-02-02 2026-03-02 2026-04-02 2026-05-02"),
        ("every 31st day", "2026-01-03..2026-04-12: 2026-01-31 2026-02-28 2026-03-31 2026-04-30"),
        (
            "every 31st day from 2026-02-28",
            "2026-01-01..2026-06-02: 2026-02-28 2026-03-31 2026-04-30 2026-05-31 2026-06-30",
        ),
        ("every 30th day", "2026-02-28..2026-05-02: 2026-02-28 2026-03-30 2026-04-30 2026-05-30"),
        (
            "every weekday",
            "2026-01-03..2026-01-10: 2025-12-29 2025-12-30 2025-12-31 2026-01-01 2026-01-02 2026-01-05 "
                + "2026-01-06 2026-01-07 2026-01-08 2026-01-09 2026-01-12",
        ),
        (
            "every weekendday",
            "2026-01-03..2026-01-21: 2026-01-03 2026-01-04 2026-01-10 2026-01-11 2026-01-17 2026-01-18 2026-01-24",
        ),
        (
            "every weekendday",
            "2026-01-04..2026-01-21: 2026-01-03 2026-01-04 2026-01-10 2026-01-11 2026-01-17 2026-01-18 2026-01-24",
        ),
        (
            "every mon,wed,fri",
            "2026-01-04..2026-01-12: 2025-12-29 2025-12-31 2026-01-02 2026-01-05 2026-01-07 2026-01-09 2026-01-12",
        ),
        ("every mon,wed,fri from 2026-01-07", "2026-01-01..2026-01-12: 2026-01-05 2026-01-07 2026-01-09 2026-01-12"),
        (
            "every tue,thu",
            "2026-01-05..2026-01-17: 2025-12-30 2026-01-01 2026-01-06 2026-01-08 2026-01-13 2026-01-15 2026-01-20",
        ),
        (
            "every wednesday,friday",
            "2026-01-01..2026-01-17: 2025-12-31 2026-01-02 2026-01-07 2026-01-09 2026-01-14 2026-01-16 2026-01-21",
        ),
        ("every mon,mon", "2026-01-01..2026-01-17: 2025-12-29 2026-01-05 2026-01-12 2026-01-19"),
        ("everytue", "2026-01-01..2026-01-17: 2025-12-30 2026-01-06 2026-01-13 2026-01-20"),
        ("every 1th day", "2026-01-01..2026-03-17: 2026-01-01 2026-02-01 2026-03-01 2026-04-01"),
    ] as [(String, String)])
    func `a custom interval cuts a span as hledger 2.0 does`(text: String, expected: String) throws {
        let period = try #require(PeriodExpression(text))
        let interval = try #require(period.interval)
        let parts = expected.split(separator: ":", omittingEmptySubsequences: false)
        let journal = parts[0].split(separator: ".")
        let written = try period.span(today: .epoch).start
        let periods = try PeriodExpression.periods(
            of: interval, from: written ?? Self.date(journal[0]), to: Self.date(journal[1]),
            adjustingStart: written == nil,
        )
        let cut = periods.map(\.start.description) + (periods.last.map { [$0.end.description] } ?? [])
        #expect(parts[1].trimmingCharacters(in: .whitespaces) == cut.joined(separator: " "))
    }

    /// hledger 2.0 refuses each, when reading it or when cutting the span.
    @Test(arguments: [
        "every 0th day", "every 32nd day", "every 15 day", "every 15th days", "every tues", "every 13/05",
        "every 02/30", "every 1/32", "every 2026/11/05", "every 5th of nov", "every 15th of month", "every 5 nov",
        "every weekdays", "every week day", "every tue, thu", "every 2 tue", "every sat,weekday", "every tue in",
    ])
    func `a custom interval hledger cannot read is refused`(text: String) {
        #expect(PeriodExpression(text)?.isEvaluable != true)
    }

    private static func date(_ text: some StringProtocol) throws -> JournalDate {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return try JournalDate(year: parts[0], month: parts[1], day: parts[2])
    }
}
