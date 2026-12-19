import Foundation

/// A period expression, as hledger 2.0 reads one after `-p`, in a `date:`
/// query and in an `assert` rule: an optional report interval, then an
/// optional start and end, each a smart date (manual, "Period expressions").
///
/// `daily`, `weekly`, `monthly`, `quarterly`, `yearly`, `biweekly`,
/// `fortnightly`, `bimonthly`, `every [N] units` and the intervals on a
/// custom day (`every 15th day`, `every tue`, `every 11/05`, `Anchor`) are
/// read.
struct PeriodExpression: Hashable {
    struct Interval: Hashable {
        var unit: CalendarUnit
        var count: Int
        /// The custom day each period starts on, or `nil` for the unit's
        /// own boundary.
        var anchor: Anchor?
    }

    /// One end of the span: the first day of `date`, or the day after its
    /// last when `atEnd` is set, which is how a lone date is a whole span.
    struct Bound: Hashable {
        var date: SmartDate
        var atEnd = false

        func resolve(today: JournalDate) throws -> JournalDate {
            let span = try date.span(today: today)
            return atEnd ? span.end : span.start
        }
    }

    var interval: Interval?
    var start: Bound?
    var end: Bound?

    /// Whether the periods can be worked out: not for `every 0th day`,
    /// `every 32nd day` or `every 32nd feb`, which hledger 2.0 reads and
    /// stops at only when it asks for the periods, so an `assert` rule
    /// naming one loads and fails as a check, and a `date:` term, which
    /// reads only the span, holds.
    var isEvaluable: Bool {
        switch interval?.anchor {
        case let .dayOfMonth(day), let .dayOfYear(_, day): (1 ... 31).contains(day)
        default: true
        }
    }

    /// Reads `text` whole, or returns `nil` when any of it is not part of
    /// the expression.
    init?(_ text: some StringProtocol) {
        var scanner = DateScanner(text)
        scanner.skipSpaces()
        interval = scanner.attempt { $0.interval() }
        scanner.skipSpaces()
        guard let span = Self.span(&scanner) else { return nil }
        (start, end) = span
        // A date the calendar does not have, such as `2026-13`, is refused
        // when read rather than when checked.
        let anyDay = JournalDate.epoch
        guard (try? start?.resolve(today: anyDay)) != nil || start == nil,
              (try? end?.resolve(today: anyDay)) != nil || end == nil else { return nil }
    }

    /// The span's first day and the day after its last, each `nil` when the
    /// expression leaves it open.
    func span(today: JournalDate) throws -> (start: JournalDate?, end: JournalDate?) {
        try (start?.resolve(today: today), end?.resolve(today: today))
    }

    /// The span's dates, in the forms hledger tries in turn: `to`, `until`,
    /// `..` or `-` before a date; two dates with `to`, `..` or `-` between
    /// them, `from` or `since` optionally in front; one date with a dash or
    /// `..` after it; `from` or `since` and a date; or a lone date, `in`
    /// optionally in front, standing for its own span. Whichever form reads
    /// the whole of what is left wins.
    private static func span(_ scanner: inout DateScanner) -> (Bound?, Bound?)? {
        let forms: [(inout DateScanner) -> (Bound?, Bound?)?] = [
            { $0.rest.isEmpty ? (nil, nil) : nil },
            { scanner in
                // `until` opens an end as `to` does, but hledger 2.0 reads it
                // here alone, never between two dates.
                scanner.skipSpaces()
                guard scanner.word("until") != nil || scanner.separator() != nil else { return nil }
                scanner.skipSpaces()
                return scanner.smartDate().map { (nil, Bound(date: $0)) }
            },
            { scanner in
                _ = scanner.word("from", "since")
                scanner.skipSpaces()
                guard let start = scanner.smartDate() else { return nil }
                let before = scanner.rest.count
                let separator = scanner.separator()
                let isTight = separator == "-" && before - scanner.rest.count == 1
                guard let end = scanner.smartDate() else {
                    return separator == "-" || separator == ".." ? (Bound(date: start), nil) : nil
                }
                // `2026-13` is more likely a mistyped date than the 13th of
                // this month, so hledger refuses a day number right after a
                // dash with no space on either side of it, and reads one
                // after `2026 - 13` as the end.
                guard !(isTight && end.isDayOfMonth) else { return nil }
                return (Bound(date: start), Bound(date: end))
            },
            { scanner in
                guard scanner.word("from", "since") != nil else { return nil }
                scanner.skipSpaces()
                return scanner.smartDate().map { (Bound(date: $0), nil) }
            },
            { scanner in
                _ = scanner.word("in ")
                scanner.skipSpaces()
                return scanner.smartDate().map { (Bound(date: $0), Bound(date: $0, atEnd: true)) }
            },
        ]
        for form in forms {
            if let span = scanner.attempt({ scanner -> (Bound?, Bound?)? in
                guard let span = form(&scanner) else { return nil }
                scanner.skipSpaces()
                return scanner.rest.isEmpty ? span : nil
            }) {
                return span
            }
        }
        return nil
    }

    // MARK: - Checkpoints

    /// The most periods an interval may cut a span into: every day of the
    /// years 1 to 9999 and some more. One line of a file anyone may have
    /// written, `assert none daily from 2000 to 400000`, asks for 145
    /// million, which takes hledger 2.0 itself more memory than a machine
    /// has, so a rule past the limit fails as one that cannot be worked out
    /// (`AssertRule.failingCheckpoints`).
    static let periodLimit = 4_000_000

    /// The periods `interval` cuts `start ..< end` into, as `hledger bal`
    /// shows them. A start the expression did not give, taken from the
    /// journal, moves back to the interval's natural boundary, the Monday of
    /// a week or the first of a month, quarter or year; one it gave is kept.
    /// The last period runs past `end` to a whole interval.
    ///
    /// No more than `periodLimit` periods and one are worked out, the one
    /// past the limit telling the caller there were more.
    static func periods(
        of interval: Interval, from start: JournalDate, to end: JournalDate, adjustingStart: Bool,
    ) -> [(start: JournalDate, end: JournalDate)] {
        if let anchor = interval.anchor { return anchor.periods(from: start, to: end, written: !adjustingStart) }
        let first = adjustingStart ? start.start(of: interval.unit) : start
        var periods: [(start: JournalDate, end: JournalDate)] = []
        var periodStart = first
        while periodStart < end, periods.count <= periodLimit {
            let (steps, overflow) = interval.count.multipliedReportingOverflow(by: periods.count + 1)
            let next = first.adding(interval.unit, overflow ? .max : steps)
            // Past the last date the calendar holds, a period stays where it
            // is, so it ends the loop rather than repeat forever.
            guard next > periodStart else { break }
            periods.append((periodStart, next))
            periodStart = next
        }
        return periods
    }
}

extension DateScanner {
    /// A report interval.
    mutating func interval() -> PeriodExpression.Interval? {
        let named: [String: PeriodExpression.Interval] = [
            "daily": .init(unit: .day, count: 1), "weekly": .init(unit: .week, count: 1),
            "monthly": .init(unit: .month, count: 1), "quarterly": .init(unit: .quarter, count: 1),
            "yearly": .init(unit: .year, count: 1), "biweekly": .init(unit: .week, count: 2),
            "fortnightly": .init(unit: .week, count: 2), "bimonthly": .init(unit: .month, count: 2),
        ]
        if let name = named.keys.first(where: { rest.hasPrefix($0) }), word(name) != nil { return named[name] }
        guard word("every") != nil else { return nil }
        skipSpaces()
        if let anchored = anchoredInterval() { return anchored }
        let count = digits().flatMap { Int($0) }
        skipSpaces()
        // hledger reads `every week` and `every 2 weeks`, never `every 2 week`
        // or `every weeks`.
        guard let unit = CalendarUnit.allCases.first(where: { word($0.rawValue + (count == nil ? "" : "s")) != nil }),
              count ?? 1 > 0 else { return nil }
        return .init(unit: unit, count: count ?? 1)
    }

    /// The word or mark between two dates, `to`, `..` or `-`, with any
    /// spaces around it. hledger 2.0 reads no space alone as one.
    mutating func separator() -> String? {
        attempt { scanner in
            scanner.skipSpaces()
            let mark = scanner.word("..", "-", "to")
            scanner.skipSpaces()
            return mark
        }
    }
}

extension SmartDate {
    var isDayOfMonth: Bool {
        if case .dayOfMonth = self { return true }
        return false
    }
}

extension JournalDate {
    /// A day every smart date can be read against, to tell one the calendar
    /// does not have from one that only depends on today: a January of a
    /// leap year, so that `02-29` and `31` both pass. Noon of 2000-01-01 in
    /// UTC is still in that January in every time zone.
    static let epoch = JournalDate(Date(timeIntervalSince1970: 946_728_000))
}
