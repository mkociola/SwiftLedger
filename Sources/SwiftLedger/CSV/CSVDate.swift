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
            return date
        }
        // A field that reads two ways is refused, as hledger refuses it:
        // `201911-02` under `%Y%-m-%d` is 2019-11-02 or 20191-1-02.
        let readings = CSVDate().parses(format[...], text[...], limit: 2)
        guard readings.count == 1, let day = try? readings[0].journalDate(in: timeZone) else {
            throw LedgerError.invalidDate(text)
        }
        return day
    }

    /// The year the fields give: 1970 where none does, as hledger takes it,
    /// and a year within the century alone, `%y`, in 1969 to 2068.
    private var year: Int {
        let century = century ?? yearOfCentury.map { $0 < 69 ? 20 : 19 } ?? 19
        return century * 100 + (yearOfCentury ?? 70)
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
        let utc = Self.utc
        if let epoch, !namesDate {
            // The seconds count from UTC: a zone the field writes says where
            // the instant is shown, and the `timezone` rule's where the
            // clock reading they give was taken.
            let instant = Date(timeIntervalSince1970: TimeInterval(epoch))
            guard zoneOffset == nil, let rulesZone else {
                return zoneOffset == nil ? JournalDate(instant, calendar: utc) : Self.local(instant)
            }
            return Self.local(instant.addingTimeInterval(-TimeInterval(rulesZone.secondsFromGMT(for: instant))))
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
        return Self.local(clock.addingTimeInterval(-TimeInterval(offset)))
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

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private static func local(_ instant: Date) -> JournalDate {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return JournalDate(instant, calendar: calendar)
    }

    /// The day the date fields name: by the day of the year, `%j`, before
    /// the month and day, and those before a week of the year, whose day of
    /// the week is a Thursday where none is written, as hledger takes it.
    /// January the 1st where nothing names a day.
    private func calendarDate() throws -> JournalDate {
        let year = year
        let january = try JournalDate(year: year, month: 1, day: 1)
        if let dayOfYear {
            guard dayOfYear >= 1, let date = Self.adding(dayOfYear - 1, to: january), date.year == year else {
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
        guard let start = utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day)),
              let moved = utc.date(byAdding: .day, value: days, to: start) else { return nil }
        let result = JournalDate(moved, calendar: utc)
        return result.year > 0 ? result : nil
    }

    /// 1 for Monday to 7 for Sunday.
    private static func isoWeekday(of date: JournalDate) -> Int {
        let start = utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day)) ?? Date()
        return (utc.component(.weekday, from: start) + 5) % 7 + 1
    }

    private static func isLeap(_ year: Int) -> Bool {
        year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    }
}
