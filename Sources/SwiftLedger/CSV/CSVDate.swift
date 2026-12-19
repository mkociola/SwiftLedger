// MARK: - Dates in CSV data

import Foundation

/// A date read from a CSV field, by a rules file's `date-format` when it has
/// one, as hledger reads it.
///
/// Without a format the field is a full date with `-`, `/` or `.` between
/// its parts, leading zeros optional, as in a journal. A format is read the
/// way Haskell's `time` library, which hledger's manual points to, reads one
/// (`CSVDate+Directives.swift`): the field has to match it to the end, in
/// one way only, a space in the format matches one or more spaces, and a
/// time may come with the date. A date-time with a zone, from `%z` or `%Z`,
/// is moved into the local time zone before its date is taken, as hledger
/// moves it, so that a late evening in one zone is the next day in another;
/// so is one the `timezone` rule places.
struct CSVDate {
    /// The century and the year within it, which `%Y` sets both of, `%C`
    /// the first and `%y` the second, the later directive winning, as
    /// hledger reads `%Y %y`. `%G`, `%f` and `%g` set the same.
    var century: Int?
    var yearOfCentury: Int?
    var month: Int?
    var day: Int?
    var dayOfYear: Int?
    /// The week of the year by `%V` (ISO 8601), `%U` (from the first
    /// Sunday) and `%W` (from the first Monday).
    var isoWeek: Int?
    var sundayWeek: Int?
    var mondayWeek: Int?
    /// The day of the week, from 1 for Monday to 7 for Sunday.
    var weekday: Int?
    var hour: Int?
    var hour12: Int?
    var isAfternoon: Bool?
    var minute: Int?
    var second: Int?
    /// Seconds since 1970-01-01 00:00 UTC, from `%s`.
    var epoch: Int?
    /// The offset from UTC the field wrote, in seconds.
    var zoneOffset: Int?

    /// - Throws: `LedgerError.invalidDate` with the field as written.
    static func read(_ text: String, format: String?, timeZone: TimeZone?) throws -> JournalDate {
        guard let format else {
            var rest = text[...]
            let parts = text.split(omittingEmptySubsequences: false) { "-/.".contains($0) }
            guard parts.count == 3, let date = try? JournalParser.consumeDate(&rest, year: nil, lineNumber: 0),
                  rest.isEmpty else { throw LedgerError.invalidDate(text) }
            // The `timezone` rule places the date's midnight in its zone
            // with no format too, so `2024-01-02` at `+0900` is the 1st here.
            guard let timeZone else { return date }
            let fields = CSVDate(
                century: date.year / 100, yearOfCentury: date.year % 100, month: date.month, day: date.day,
            )
            return try fields.journalDate(in: timeZone)
        }
        // A field that reads two ways is refused, as hledger refuses it:
        // `201911-02` under `%Y%-m-%d` is 2019-11-02 or 20191-1-02.
        var deadEnds: Set<DeadEnd> = []
        let written = writingOutCompounds(format)
        let readings = CSVDate().parses(written[...], text[...], limit: 2, deadEnds: &deadEnds)
        guard readings.count == 1, let day = try? readings[0].journalDate(in: timeZone) else {
            throw LedgerError.invalidDate(text)
        }
        return day
    }

    /// The year the fields give: 1970 where none does, as hledger takes it,
    /// and a year within the century alone, `%y`, in 1969 to 2068. A year
    /// past the largest `Int`, which `%C` can write in seventeen digits, is
    /// no date here.
    private func year() throws -> Int {
        let century = century ?? yearOfCentury.map { $0 < 69 ? 20 : 19 } ?? 19
        let (hundreds, overflow) = century.multipliedReportingOverflow(by: 100)
        let (year, past) = hundreds.addingReportingOverflow(yearOfCentury ?? 70)
        guard !overflow, !past else { throw LedgerError.invalidDate("") }
        return year
    }

    /// Whether a directive other than `%s` names part of the date, which
    /// `%s` then gives way to.
    private var namesDate: Bool {
        [century, yearOfCentury, month, day, dayOfYear, isoWeek, sundayWeek, mondayWeek, weekday]
            .contains { $0 != nil }
    }

    /// The date read, moved into the local zone from the zone the field
    /// wrote or, failing that, from `rulesZone`.
    private func journalDate(in rulesZone: TimeZone?) throws -> JournalDate {
        let utc = JournalDate.calendar
        if let epoch, !namesDate {
            // The seconds count from UTC: a zone the field writes says where
            // the instant is shown, and the `timezone` rule's where the
            // clock reading they give was taken.
            let instant = Date(timeIntervalSince1970: TimeInterval(epoch))
            guard zoneOffset == nil, let rulesZone else {
                return try zoneOffset == nil ? Self.day(of: instant, in: utc) : Self.local(instant)
            }
            return try Self.local(instant.addingTimeInterval(-TimeInterval(rulesZone.secondsFromGMT(for: instant))))
        }
        let date = try calendarDate()
        let hour = try clockHour()
        guard (0 ... 59).contains(minute ?? 0), (0 ... 60).contains(second ?? 0) else {
            throw LedgerError.invalidDate("")
        }
        guard zoneOffset != nil || rulesZone != nil,
              let midnight = utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day))
        else { return date }
        let clock = midnight.addingTimeInterval(TimeInterval(hour * 3600 + (minute ?? 0) * 60 + (second ?? 0)))
        let offset = zoneOffset ?? rulesZone?.secondsFromGMT(for: clock) ?? 0
        return try Self.local(clock.addingTimeInterval(-TimeInterval(offset)))
    }

    /// The hour of the day, from `%H` or from `%I` and `%p`.
    private func clockHour() throws -> Int {
        if let hour12 {
            guard (1 ... 12).contains(hour12) else { throw LedgerError.invalidDate("") }
            return hour12 % 12 + (isAfternoon == true ? 12 : 0)
        }
        guard (0 ... 23).contains(hour ?? 0) else { throw LedgerError.invalidDate("") }
        return hour ?? 0
    }

    private static func local(_ instant: Date) throws -> JournalDate {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return try day(of: instant, in: calendar)
    }

    /// The day `instant` falls on, where the calendar has one to show for
    /// it. Foundation counts the years before the year 1 back from it, so
    /// that 250 BC would be kept as the year 250, and shows every instant
    /// past the year 506712 as one same day. hledger shows the real year
    /// for both, which `JournalDate` cannot hold or the calendar cannot
    /// reach, so such an instant is refused rather than read as another day.
    private static func day(of instant: Date, in calendar: Calendar) throws -> JournalDate {
        let parts = calendar.dateComponents([.era, .year], from: instant)
        guard parts.era == 1, let year = parts.year, year <= 506_712 else { throw LedgerError.invalidDate("") }
        return JournalDate(instant, calendar: calendar)
    }

    /// The day the date fields name: by the day of the year, `%j`, before
    /// the month and day, and those before a week of the year, whose day of
    /// the week is a Thursday where none is written, as hledger takes it.
    /// January the 1st where nothing names a day.
    private func calendarDate() throws -> JournalDate {
        let year = try year()
        let january = try JournalDate(year: year, month: 1, day: 1)
        if let dayOfYear {
            guard (1 ... 366).contains(dayOfYear), let date = Self.adding(dayOfYear - 1, to: january),
                  date.year == year
            else {
                throw LedgerError.invalidDate("")
            }
            return date
        }
        if month != nil || day != nil { return try JournalDate(year: year, month: month ?? 1, day: day ?? 1) }
        let first = Self.isoWeekday(of: january)
        let weekday = weekday ?? 4
        if let isoWeek {
            // ISO week 1 is the one holding the year's first Thursday.
            let weeks = first == 4 || first == 3 && Self.isLeap(year) ? 53 : 52
            guard (1 ... weeks).contains(isoWeek) else { throw LedgerError.invalidDate("") }
            let offset = (first <= 4 ? 1 - first : 8 - first) + (isoWeek - 1) * 7 + weekday - 1
            guard let date = Self.adding(offset, to: january) else { throw LedgerError.invalidDate("") }
            return date
        }
        // Week 1 begins on the year's first Sunday or Monday, and the days
        // before it are week 0. The day has to fall in the year.
        let offset: Int? = if let sundayWeek {
            (7 - first % 7) % 7 + (sundayWeek - 1) * 7 + weekday % 7
        } else if let mondayWeek {
            (8 - first) % 7 + (mondayWeek - 1) * 7 + weekday - 1
        } else { 0 }
        guard let offset, let date = Self.adding(offset, to: january), date.year == year else {
            throw LedgerError.invalidDate("")
        }
        return date
    }

    private static func adding(_ days: Int, to date: JournalDate) -> JournalDate? {
        let utc = JournalDate.calendar
        guard let start = utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day)),
              let moved = utc.date(byAdding: .day, value: days, to: start) else { return nil }
        let result = JournalDate(moved, calendar: utc)
        return result.year > 0 ? result : nil
    }

    /// 1 for Monday to 7 for Sunday.
    private static func isoWeekday(of date: JournalDate) -> Int {
        let utc = JournalDate.calendar
        let start = utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day)) ?? Date()
        return (utc.component(.weekday, from: start) + 5) % 7 + 1
    }

    private static func isLeap(_ year: Int) -> Bool {
        year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    }
}
