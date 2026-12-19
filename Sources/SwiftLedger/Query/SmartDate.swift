import Foundation

/// A unit of calendar time, as hledger's smart dates and report intervals
/// count in them.
enum CalendarUnit: String, CaseIterable {
    case day, week, month, quarter, year
}

/// A date as hledger's smart date syntax writes it, which is a span of days:
/// `2009` is a year, `2009-01` a month, `last week` a week, `21` one day.
///
/// A relative date stays unresolved until a day is given to read it from, so
/// that parsing a journal never reads the clock: an `assert` rule written
/// `to this month` means a different month each month, and is checked
/// against the day the caller names.
enum SmartDate: Hashable {
    /// A year, a month of one or a day of one, all written out.
    case exact(year: Int, month: Int?, day: Int?)
    /// A quarter, of the current year when none is written: `2009q1`, `q4`.
    case quarter(year: Int?, Int)
    /// A month and maybe a day of the current year: `10/1`, `october`.
    case monthDay(month: Int, day: Int?)
    /// A day of the current month: `21`.
    case dayOfMonth(Int)
    /// The unit `offset` units from the one holding today: `today`,
    /// `last month`, `in 3 days`, `2 weeks ago`, `-7 days`.
    case relative(CalendarUnit, offset: Int)
    /// The day of the week after today, or before it for a negative
    /// direction: `next tuesday`, `last tuesday`. Monday is 1.
    case weekday(Int, forward: Bool)
    /// The month after the current one, or before it: `next february`.
    case monthName(Int, forward: Bool)

    /// The days the date covers, from its first to the day after its last.
    func span(today: JournalDate) throws -> (start: JournalDate, end: JournalDate) {
        switch self {
        case let .exact(year, month, day):
            let start = try JournalDate(year: year, month: month ?? 1, day: day ?? 1)
            return (start, start.adding(day != nil ? .day : month != nil ? .month : .year, 1))
        case let .quarter(year, quarter):
            let start = try JournalDate(year: year ?? today.year, month: quarter * 3 - 2, day: 1)
            return (start, start.adding(.quarter, 1))
        case let .monthDay(month, day):
            let start = try Self.day(day ?? 1, of: month, in: today.year)
            return (start, start.adding(day == nil ? .month : .day, 1))
        case let .dayOfMonth(day):
            let start = try Self.day(day, of: today.month, in: today.year)
            return (start, start.adding(.day, 1))
        case let .relative(unit, offset):
            let start = today.start(of: unit).adding(unit, offset)
            return (start, start.adding(unit, 1))
        case let .weekday(weekday, forward):
            var day = today.adding(.day, forward ? 1 : -1)
            while day.weekday != weekday {
                day = day.adding(.day, forward ? 1 : -1)
            }
            return (day, day.adding(.day, 1))
        case let .monthName(month, forward):
            let year = forward ? (month > today.month ? today.year : today.year + 1)
                : (month < today.month ? today.year : today.year - 1)
            let start = try JournalDate(year: year, month: month, day: 1)
            return (start, start.adding(.month, 1))
        }
    }

    /// The `day` of a month, or the month's last day where it has fewer, as
    /// hledger 2.0 reads `2/29` in a year with no such day, or `31` in a
    /// month of thirty, rather than read no day at all.
    private static func day(_ day: Int, of month: Int, in year: Int) throws -> JournalDate {
        let first = try JournalDate(year: year, month: month, day: 1)
        return min(first.adding(.day, day - 1), first.adding(.month, 1).adding(.day, -1))
    }
}

extension JournalDate {
    /// The Gregorian calendar in UTC, weeks starting on Monday as hledger
    /// starts them, for arithmetic on days that have no time of day.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    /// The date `count` units away, a month added to the 31st landing on the
    /// month's last day.
    ///
    /// Foundation's calendar stops at the year 506713 whatever it is asked
    /// to add, but returns the date unchanged for a count near `Int.max`, so
    /// a count an `assert` rule writes is capped well inside that range
    /// first, where a week's or a quarter's multiple cannot overflow either.
    /// A date past that year, which a query may name, stays where it is too.
    func adding(_ unit: CalendarUnit, _ count: Int) -> JournalDate {
        let limit = 1_000_000_000
        let count = min(max(count, -limit), limit)
        let components = switch unit {
        case .day: DateComponents(day: count)
        case .week: DateComponents(day: 7 * count)
        case .month: DateComponents(month: count)
        case .quarter: DateComponents(month: 3 * count)
        case .year: DateComponents(year: count)
        }
        guard let base = Self.calendar.date(from: DateComponents(year: year, month: month, day: day)),
              let date = Self.calendar.date(byAdding: components, to: base) else { return self }
        return JournalDate(date, calendar: Self.calendar)
    }

    /// The first day of the unit holding this date.
    func start(of unit: CalendarUnit) -> JournalDate {
        switch unit {
        case .day: self
        case .week: adding(.day, 1 - weekday)
        case .month: adding(.day, 1 - day)
        case .quarter: adding(.day, 1 - day).adding(.month, -((month - 1) % 3))
        case .year: adding(.day, 1 - day).adding(.month, 1 - month)
        }
    }

    /// The day of the week, Monday 1 to Sunday 7.
    ///
    /// Counted in whole days from 1970-01-01, a Thursday, with the civil
    /// calendar's 400-year cycle rather than through Foundation, which has
    /// no date for a year as far off as a query may name. The cycles
    /// themselves are left out of the count: one is 146097 days, a whole
    /// number of weeks, and multiplying them out passes the largest `Int`
    /// for a year of seventeen digits.
    var weekday: Int {
        let shifted = month <= 2 ? year - 1 : year
        let yearOfEra = (shifted % 400 + 400) % 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = dayOfEra - 719_468
        return ((days + 3) % 7 + 7) % 7 + 1
    }
}
