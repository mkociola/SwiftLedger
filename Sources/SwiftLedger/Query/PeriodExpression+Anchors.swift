import Foundation

extension PeriodExpression {
    /// The day a report interval on a custom day starts each period on
    /// (manual, "More complex report intervals" and "Multiple weekday
    /// intervals"): `every tue`, `every mon,wed,fri`, `every 15th day`,
    /// `every 2nd monday`, `every 11/05` and their other spellings.
    ///
    /// hledger 2.0 finds the first period's start differently for each, and
    /// the rules here are the ones its reports show rather than ones the
    /// manual states: a weekday moves back to the last one on or before the
    /// span's start, a day of the month or of the year forward to the next
    /// one on or after it, and a weekday of the month back when the start is
    /// the journal's and forward when the expression wrote it.
    enum Anchor: Hashable {
        /// Days of the week, Monday 1, in order and without repeats. Each
        /// week is cut at every one of them, and the first period starts on
        /// the first of them. `every Nth day of week` is the one day N
        /// counted from Monday, which may fall in the week before or after.
        case weekdays([Int])
        /// A day of the month, the last day of a month too short for it.
        case dayOfMonth(Int)
        /// The `ordinal`th `weekday` of the month, counted on from the
        /// month's first one, so a fifth Wednesday a month lacks falls in
        /// the next.
        case weekdayOfMonth(ordinal: Int, weekday: Int)
        /// A month and day of the year. A day past the month's end runs on
        /// into the next month, `every 30th feb` being the 2nd or the 1st of
        /// March, as hledger 2.0 reads it, and each later period starts a
        /// whole number of years after the first.
        case dayOfYear(month: Int, day: Int)

        /// The periods the anchor cuts `start ..< end` into, the last one
        /// running past `end` to the next boundary. `written` tells a start
        /// the expression gave from one taken from the journal. They stop
        /// one past `PeriodExpression.periodLimit`.
        func periods(
            from start: JournalDate, to end: JournalDate, written: Bool,
        ) -> [(start: JournalDate, end: JournalDate)] {
            let first = first(around: start, written: written)
            var bounds = [first]
            var step = 1
            // A boundary that does not move past the last one is passed over,
            // as hledger passes over the zeroth Monday of a month that is the
            // first period's own start; twice in a row means the calendar has
            // run out, which ends the loop rather than repeating forever.
            let limit = PeriodExpression.periodLimit + 1
            while let last = bounds.last, last < end, step - bounds.count < 2, bounds.count <= limit {
                let next = boundary(step, from: first)
                step += 1
                if next > last { bounds.append(next) }
            }
            guard bounds.count > 1 else { return [] }
            return zip(bounds, bounds.dropFirst()).map { (start: $0, end: $1) }
        }

        /// Where the first period starts, for a span starting on `date`.
        private func first(around date: JournalDate, written: Bool) -> JournalDate {
            let month = date.start(of: .month)
            switch self {
            case let .weekdays(days):
                // A day that falls outside the week, as the 0th and the 9th
                // do, does not count as this week's.
                let week = date.start(of: .week)
                let candidate = week.adding(.day, days[0] - 1)
                return (1 ... 7).contains(days[0]) && candidate <= date ? candidate : candidate.adding(.week, -1)
            case let .dayOfMonth(day):
                let candidate = Self.day(day, of: month)
                return candidate >= date ? candidate : Self.day(day, of: month.adding(.month, 1))
            case let .dayOfYear(monthOfYear, day):
                let year = date.start(of: .year)
                let candidate = year.adding(.month, monthOfYear - 1).adding(.day, day - 1)
                return candidate >= date ? candidate : year.adding(.month, monthOfYear + 11).adding(.day, day - 1)
            case let .weekdayOfMonth(ordinal, weekday):
                // A candidate that falls outside its own month does not count
                // as this month's, whichever way the start moves.
                let candidate = Self.weekday(weekday, ordinal, of: month)
                let isThisMonth = candidate.start(of: .month) == month
                if written {
                    return isThisMonth && candidate >= date
                        ? candidate : Self.weekday(weekday, ordinal, of: month.adding(.month, 1))
                }
                return isThisMonth && candidate <= date
                    ? candidate : Self.weekday(weekday, ordinal, of: month.adding(.month, -1))
            }
        }

        /// The `step`th boundary after `first`. The months and years count
        /// from the one `first` falls in, so a fifth weekday that spilled
        /// into the next month is followed by the one of the month after.
        private func boundary(_ step: Int, from first: JournalDate) -> JournalDate {
            switch self {
            case let .weekdays(days):
                first.adding(.week, step / days.count).adding(.day, days[step % days.count] - days[0])
            case let .dayOfMonth(day):
                Self.day(day, of: first.start(of: .month).adding(.month, step))
            case .dayOfYear:
                first.adding(.year, step)
            case let .weekdayOfMonth(ordinal, weekday):
                Self.weekday(weekday, ordinal, of: first.start(of: .month).adding(.month, step))
            }
        }

        /// The `day`th day of the month starting on `month`, or its last.
        private static func day(_ day: Int, of month: JournalDate) -> JournalDate {
            let length = month.adding(.month, 1).adding(.day, -1).day
            return month.adding(.day, min(day, length) - 1)
        }

        /// The `ordinal`th `weekday` counted from the first one on or after
        /// `month`'s first day. hledger reads an ordinal of any size, so the
        /// weeks are counted without passing the largest `Int`, and
        /// `adding(_:_:)` stops at the calendar's end from there.
        private static func weekday(_ weekday: Int, _ ordinal: Int, of month: JournalDate) -> JournalDate {
            let (weeks, overflow) = (ordinal - 1).multipliedReportingOverflow(by: 7)
            let days = overflow ? Int.max : weeks.addingReportingOverflow((weekday - month.weekday + 7) % 7)
                .partialValue
            return month.adding(.day, days)
        }
    }
}

extension DateScanner {
    /// The interval on a custom day after `every`, with the unit it repeats
    /// in, or `nil` when the text names none.
    mutating func anchoredInterval() -> PeriodExpression.Interval? {
        guard let anchor = attempt({ $0.anchor() }) else { return nil }
        let unit: CalendarUnit = switch anchor {
        case .weekdays: .week
        case .dayOfMonth, .weekdayOfMonth: .month
        case .dayOfYear: .year
        }
        return .init(unit: unit, count: 1, anchor: anchor)
    }

    private mutating func anchor() -> PeriodExpression.Anchor? {
        // `weekday` would otherwise read as the unit `week` and a stray `day`.
        if word("weekendday") != nil { return .weekdays([6, 7]) }
        if word("weekday") != nil { return .weekdays([1, 2, 3, 4, 5]) }
        if let days = attempt({ $0.weekdayList() }) { return .weekdays(days) }
        if let ordinal = attempt({ $0.ordinal() }) {
            skipSpaces()
            return ordinalAnchor(ordinal)
        }
        if let month = wholeName(in: Self.months) {
            skipSpaces()
            guard let day = ordinal() else { return nil }
            return dayOfYear(month: month, day: day, checked: false)
        }
        guard let month = digits().flatMap({ $0.count <= 2 ? Int($0) : nil }),
              let separator = rest.first, "-/.".contains(separator) else { return nil }
        rest = rest.dropFirst()
        guard let day = digits().flatMap({ $0.count <= 2 ? Int($0) : nil }) else { return nil }
        return dayOfYear(month: month, day: day)
    }

    /// What follows `every Nth`: `day`, `day of week`, `day of month`, a
    /// weekday or a month name.
    private mutating func ordinalAnchor(_ ordinal: Int) -> PeriodExpression.Anchor? {
        if word("day") != nil {
            if attempt({ $0.of("week") }) != nil { return .weekdays([ordinal]) }
            _ = attempt { $0.of("month") }
            return .dayOfMonth(ordinal)
        }
        if let weekday = wholeName(in: Self.weekdays) {
            _ = attempt { $0.of("month") }
            return .weekdayOfMonth(ordinal: ordinal, weekday: weekday)
        }
        guard let month = wholeName(in: Self.months) else { return nil }
        return dayOfYear(month: month, day: ordinal, checked: false)
    }

    /// A month and day, with `of year` optionally after it. Written in
    /// digits, `11/05`, the calendar has to have the day in a leap year;
    /// written with the month's name, any day is read, as hledger reads
    /// `every 30th feb` (`PeriodExpression.isEvaluable`).
    private mutating func dayOfYear(month: Int, day: Int, checked: Bool = true) -> PeriodExpression.Anchor? {
        _ = attempt { $0.of("year") }
        guard !checked || (try? JournalDate(year: 2000, month: month, day: day)) != nil else { return nil }
        return .dayOfYear(month: month, day: day)
    }

    /// Weekday names joined by commas and nothing else, in week order.
    private mutating func weekdayList() -> [Int]? {
        var days: Set<Int> = []
        repeat {
            guard let day = wholeName(in: Self.weekdays) else { return nil }
            days.insert(day)
        } while word(",") != nil
        return days.sorted()
    }

    /// A number with `st`, `nd`, `rd` or `th` after it, whichever it is.
    private mutating func ordinal() -> Int? {
        guard let number = digits().flatMap({ Int($0) }), word("st", "nd", "rd", "th") != nil else { return nil }
        return number
    }

    /// ` of WORD`, the spaces before it required.
    private mutating func of(_ unit: String) -> Bool? {
        guard rest.first == " " || rest.first == "\t" else { return nil }
        skipSpaces()
        guard word("of") != nil else { return nil }
        skipSpaces()
        return word(unit) != nil ? true : nil
    }

    /// A name from `names`, whole or by its first three letters, that no
    /// letter follows, so that `mon` is not read out of `month`.
    private mutating func wholeName(in names: [String]) -> Int? {
        attempt { scanner in
            guard let index = names.firstIndex(where: { scanner.word($0, String($0.prefix(3))) != nil }),
                  scanner.rest.first?.isLetter != true else { return nil }
            return index + 1
        }
    }
}
