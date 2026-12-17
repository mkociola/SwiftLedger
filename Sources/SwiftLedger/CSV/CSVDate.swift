// MARK: - Dates in CSV data

import Foundation

/// A date read from a CSV field, by a rules file's `date-format` when it has
/// one, as hledger reads it.
///
/// Without a format the field is a full date with `-`, `/` or `.` between
/// its parts, leading zeros optional, as in a journal. A format is read the
/// way `strptime` reads one, with the directives hledger's manual shows: the
/// field has to match it to the end, a space in the format matches one or
/// more spaces, `%-m` and the like make a leading zero optional, and a time
/// may come with the date. A date-time with a zone, from `%z` or `%Z` or
/// from the `timezone` rule, is moved into the local time zone before its
/// date is taken, as hledger moves it, so that a late evening in one zone is
/// the next day in another.
struct CSVDate {
    private var year: Int?
    private var month: Int?
    private var day: Int?
    private var dayOfYear: Int?
    private var hour: Int?
    private var minute: Int?
    private var second: Int?
    private var isAfternoon: Bool?
    private var zone: TimeZone?

    /// - Throws: `LedgerError.invalidDate` with the field as written.
    static func read(_ text: String, format: String?, timeZone: TimeZone?) throws -> JournalDate {
        guard let format else {
            var rest = text[...]
            let parts = text.split(omittingEmptySubsequences: false) { "-/.".contains($0) }
            guard parts.count == 3, let date = try? JournalParser.consumeDate(&rest, year: nil, lineNumber: 0),
                  rest.isEmpty else { throw LedgerError.invalidDate(text) }
            return date
        }
        var date = CSVDate()
        var input = text[...]
        guard date.match(format[...], &input), input.isEmpty, let day = try? date.journalDate(in: timeZone) else {
            throw LedgerError.invalidDate(text)
        }
        return day
    }

    /// The date read, moved into the local zone from `zone`, or from the
    /// zone the field wrote, when there is one.
    private func journalDate(in rulesZone: TimeZone?) throws -> JournalDate {
        guard let year else { throw LedgerError.invalidDate("") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        if let dayOfYear {
            guard let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let date = calendar.date(byAdding: .day, value: dayOfYear - 1, to: first)
            else { throw LedgerError.invalidDate("") }
            return JournalDate(date, calendar: calendar)
        }
        let date = try JournalDate(year: year, month: month ?? 1, day: day ?? 1)
        let (hour, minute, second) = (hour ?? 0, minute ?? 0, second ?? 0)
        guard hour < 24, minute < 60, second <= 60 else { throw LedgerError.invalidDate("") }
        guard let zone = zone ?? rulesZone else { return date }
        calendar.timeZone = zone
        let components = DateComponents(
            year: year, month: date.month, day: date.day,
            hour: isAfternoon.map { hour % 12 + ($0 ? 12 : 0) } ?? hour, minute: minute, second: second,
        )
        guard let instant = calendar.date(from: components) else { throw LedgerError.invalidDate("") }
        calendar.timeZone = .current
        return JournalDate(instant, calendar: calendar)
    }

    /// Reads `input` against `format`, directive by directive, and says
    /// whether it matched.
    private mutating func match(_ format: Substring, _ input: inout Substring) -> Bool {
        var format = format
        while let next = format.first {
            format = format.dropFirst()
            if next == " " {
                let spaces = input.prefix(while: \.isWhitespace)
                guard !spaces.isEmpty else { return false }
                input = input.dropFirst(spaces.count)
            } else if next == "%" {
                let padded = !["-", "_"].contains(format.first)
                if !padded || format.first == "0" { format = format.dropFirst() }
                guard let directive = format.first, read(directive, padded: padded, &input) else { return false }
                format = format.dropFirst()
            } else {
                guard input.first == next else { return false }
                input = input.dropFirst()
            }
        }
        return true
    }

    /// The numeric directives: the field each sets, and how many digits it
    /// reads with its leading zeros and without them. A width of zero is
    /// padded with a space instead (`%e`, `%k`, `%l`).
    private nonisolated(unsafe) static let numbers: [Character: Number] = [
        "Y": Number(\.year, 4), "m": Number(\.month, 2), "d": Number(\.day, 2), "e": Number(\.day, 0),
        "j": Number(\.dayOfYear, 3), "H": Number(\.hour, 2), "I": Number(\.hour, 2), "k": Number(\.hour, 0),
        "l": Number(\.hour, 0), "M": Number(\.minute, 2), "S": Number(\.second, 2),
    ]

    private struct Number {
        var field: WritableKeyPath<CSVDate, Int?>
        var padded: Int

        init(_ field: WritableKeyPath<CSVDate, Int?>, _ padded: Int) {
            self.field = field
            self.padded = padded
        }
    }

    /// The compound directives, read as the directives they stand for.
    private static let compounds: [Character: Substring] = [
        "T": "%H:%M:%S", "D": "%m/%d/%y", "F": "%Y-%m-%d", "R": "%H:%M",
    ]

    private mutating func read(_ letter: Character, padded: Bool, _ input: inout Substring) -> Bool {
        if let number = Self.numbers[letter] {
            if number.padded == 0, input.first == " " { input = input.dropFirst() }
            let width = number.padded == 0 ? 2 : number.padded
            let value = Self.number(&input, digits: (padded && number.padded > 0 ? width : 1) ... width)
            self[keyPath: number.field] = value
            return value != nil
        }
        if let compound = Self.compounds[letter] { return match(compound, &input) }
        return readNamed(letter, &input)
    }

    /// The directives that read no number of digits: a two-digit year, a
    /// month or weekday name, AM or PM, a zone, and `%%`.
    private mutating func readNamed(_ letter: Character, _ input: inout Substring) -> Bool {
        switch letter {
        case "y": year = Self.number(&input, digits: 2 ... 2).map { $0 < 69 ? 2000 + $0 : 1900 + $0 }
        case "b", "h", "B": month = Self.name(&input, in: Self.months).map { $0 + 1 }; return month != nil
        case "a", "A": return Self.name(&input, in: Self.weekdays) != nil
        case "p", "P": isAfternoon = Self.name(&input, in: [["am"], ["pm"]]).map { $0 == 1 }; return isAfternoon != nil
        case "z", "Z": zone = Self.zone(&input); return zone != nil
        case "%": guard input.first == "%" else { return false }; input = input.dropFirst(); return true
        default: return false
        }
        return year != nil
    }

    private static func number(_ input: inout Substring, digits: ClosedRange<Int>) -> Int? {
        let found = input.prefix(digits.upperBound).prefix(while: \.isASCIIDigit)
        guard found.count >= digits.lowerBound, let value = Int(found) else { return nil }
        input = input.dropFirst(found.count)
        return value
    }

    private static func spacePadded(_ input: inout Substring) -> Int? {
        if input.first == " " { input = input.dropFirst() }
        return number(&input, digits: 1 ... 2)
    }

    private static let months = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
    ].map { [$0, String($0.prefix(3))] }

    private static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
        .map { [$0, String($0.prefix(3))] }

    /// The index of the name `input` opens with, in any case, the longer
    /// spelling of each tried first.
    private static func name(_ input: inout Substring, in names: [[String]]) -> Int? {
        for (index, spellings) in names.enumerated() {
            for spelling in spellings where input.lowercased().hasPrefix(spelling) {
                input = input.dropFirst(spelling.count)
                return index
            }
        }
        return nil
    }

    /// `+HHMM`, `-HHMM`, `+HH:MM`, or a zone name hledger knows.
    private static func zone(_ input: inout Substring) -> TimeZone? {
        let name = input.prefix { $0.isLetter }
        if !name.isEmpty, let zone = try? CSVRules.timeZone(String(name), line: 0) {
            input = input.dropFirst(name.count)
            return zone
        }
        let offset = input.prefix(6).filter { $0 != ":" }.prefix(5)
        guard offset.count == 5, let zone = try? CSVRules.timeZone(String(offset), line: 0) else { return nil }
        input = input.dropFirst(input.prefix(6).contains(":") ? 6 : 5)
        return zone
    }
}
