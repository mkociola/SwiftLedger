import Foundation

/// A calendar date (year, month, day) with no time or timezone component.
///
/// Used for all transaction dates in plain-text accounting files, avoiding the
/// timezone-related off-by-one-day bugs that `Foundation.Date` introduces.
public struct JournalDate: Sendable, Codable, Hashable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Throws `LedgerError.invalidDate` for a day the Gregorian calendar does
    /// not have, `2024-02-30` and `2023-02-29` as much as `2024-13-01`: hledger
    /// refuses a journal dated that way, and a day kept here that no calendar
    /// has would come out of `date(timeZone:)` as some other day.
    public init(year: Int, month: Int, day: Int) throws {
        let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let monthLengths = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard year > 0,
              (1 ... 12).contains(month),
              (1 ... monthLengths[month - 1]).contains(day)
        else {
            throw LedgerError.invalidDate(Self.text(year, month, day))
        }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Creates a `JournalDate` from a `Foundation.Date` in the given calendar.
    ///
    /// Defaults to Gregorian: journal dates are Gregorian by ledger-format
    /// convention, matching `date(timeZone:)`, regardless of the device
    /// calendar. Pass a calendar explicitly to override.
    public init(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            preconditionFailure("Calendar failed to extract year/month/day from date")
        }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Today's date in the Gregorian calendar.
    public static var today: JournalDate {
        JournalDate(Date())
    }

    /// Returns a `Foundation.Date` at midnight in the given timezone.
    public func date(timeZone: TimeZone = .current) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let components = DateComponents(year: year, month: month, day: day)
        guard let result = cal.date(from: components) else {
            preconditionFailure("Calendar failed to construct date from \(self)")
        }
        return result
    }

    public var description: String {
        Self.text(year, month, day)
    }

    /// The date as `YYYY-MM-DD`, the year with more digits where it has them.
    ///
    /// The `l` makes the format read the whole of each `Int`. A plain `%d`
    /// reads 32 bits, which wrote the year 25252734927768413, one hledger
    /// reads, as -2030433443.
    private static func text(_ year: Int, _ month: Int, _ day: Int) -> String {
        String(format: "%04ld-%02ld-%02ld", year, month, day)
    }

    public static func < (lhs: JournalDate, rhs: JournalDate) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }
}
