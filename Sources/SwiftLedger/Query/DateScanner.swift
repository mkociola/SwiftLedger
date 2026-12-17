import Foundation

/// Reads hledger's smart dates off the front of a period expression.
///
/// Every reader either consumes what it read and returns it, or returns
/// `nil` and leaves `rest` where it was, so that a caller can try the forms
/// one after another, as the grammar's alternatives overlap: `2026-01` is a
/// month, `2026 - 13` a span, and `jan-apr` two months with a dash between.
struct DateScanner {
    /// What is left to read, lowercased.
    var rest: Substring

    init(_ text: some StringProtocol) {
        rest = text.lowercased()[...]
    }

    var isAtEnd: Bool {
        rest.isEmpty
    }

    mutating func skipSpaces() {
        rest = rest.drop { $0 == " " || $0 == "\t" }
    }

    /// Runs `read` and keeps what it consumed only when it gives a value.
    mutating func attempt<T>(_ read: (inout DateScanner) -> T?) -> T? {
        var copy = self
        guard let value = read(&copy) else { return nil }
        self = copy
        return value
    }

    /// Consumes the first of `words` the text starts with.
    mutating func word(_ words: String...) -> String? {
        guard let word = words.first(where: { rest.hasPrefix($0) }) else { return nil }
        rest = rest.dropFirst(word.count)
        return word
    }

    /// Consumes a run of ASCII digits.
    mutating func digits() -> Substring? {
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        rest = rest.dropFirst(digits.count)
        return digits
    }

    private static let months = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
    ]
    private static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    /// Consumes a name from `names`, whole or by its first three letters,
    /// and returns its number counting from 1.
    private mutating func name(in names: [String]) -> Int? {
        names.firstIndex { word($0, String($0.prefix(3))) != nil }.map { $0 + 1 }
    }

    /// Consumes a unit, singular or plural.
    mutating func unit() -> CalendarUnit? {
        for unit in CalendarUnit.allCases where word(unit.rawValue + "s", unit.rawValue) != nil {
            return unit
        }
        return nil
    }

    // MARK: - Smart dates

    /// Reads one smart date, in any of the forms hledger's manual lists
    /// under "Smart dates".
    mutating func smartDate() -> SmartDate? {
        attempt { $0.named() } ?? attempt { $0.relative() } ?? attempt { $0.numeric() }
            ?? attempt { scanner in scanner.name(in: Self.months).map { .monthDay(month: $0, day: nil) } }
    }

    /// `yesterday`, `today`, `tomorrow`, and `last`, `this` or `next`
    /// before a unit, a weekday or a month.
    private mutating func named() -> SmartDate? {
        let days = ["yesterday": -1, "today": 0, "tomorrow": 1]
        if let day = word("yesterday", "today", "tomorrow") { return .relative(.day, offset: days[day] ?? 0) }
        guard let which = word("last", "this", "next") else { return nil }
        skipSpaces()
        let offset = ["last": -1, "this": 0, "next": 1][which] ?? 0
        if let unit = unit() { return .relative(unit, offset: offset) }
        if let weekday = name(in: Self.weekdays) { return .weekday(weekday, forward: offset >= 0) }
        if let month = name(in: Self.months) { return .monthName(month, forward: offset >= 0) }
        return nil
    }

    /// `in N units`, `N units ago`, `N units ahead`, and a signed `-N units`
    /// or bare `N units`.
    private mutating func relative() -> SmartDate? {
        let isIn = word("in ") != nil
        skipSpaces()
        let sign = isIn ? nil : word("-", "+")
        guard let digits = digits(), let count = Int(digits) else { return nil }
        skipSpaces()
        guard let unit = unit() else { return nil }
        let ago = attempt { scanner -> Bool? in
            scanner.skipSpaces()
            return scanner.word("ago", "ahead").map { $0 == "ago" }
        }
        if isIn, ago != nil { return nil }
        return .relative(unit, offset: (ago == true || sign == "-") ? -count : count)
    }

    /// The forms written in digits: `2009-01-01`, `2009/1`, `2009`,
    /// `20090101`, `200901`, `2009q1`, `q1`, `10/1` and `21`.
    private mutating func numeric() -> SmartDate? {
        if word("q") != nil {
            guard let quarter = digits().flatMap({ Int($0) }), (1 ... 4).contains(quarter) else { return nil }
            return .quarter(year: nil, quarter)
        }
        guard let first = digits(), let number = Int(first) else { return nil }
        if first.count >= 4 {
            if word("q") != nil {
                guard let quarter = digits().flatMap({ Int($0) }), (1 ... 4).contains(quarter) else { return nil }
                return .quarter(year: number, quarter)
            }
            if first.count == 8 { return .exact(year: number / 10000, month: number / 100 % 100, day: number % 100) }
            if first.count == 6 { return .exact(year: number / 100, month: number % 100, day: nil) }
            let parts = attempt { $0.separatedNumbers(max: 2) } ?? []
            return .exact(year: number, month: parts.first, day: parts.dropFirst().first)
        }
        guard first.count <= 2 else { return nil }
        if let day = attempt({ $0.separatedNumbers(max: 1) })?.first {
            return .monthDay(month: number, day: day)
        }
        return .dayOfMonth(number)
    }

    /// Up to `max` numbers of one or two digits, each behind the same
    /// separator, `-`, `/` or `.`.
    private mutating func separatedNumbers(max: Int) -> [Int]? {
        guard let separator = rest.first, "-/.".contains(separator) else { return nil }
        var numbers: [Int] = []
        while numbers.count < max, let next = attempt({ scanner -> Int? in
            guard scanner.rest.first == separator else { return nil }
            scanner.rest = scanner.rest.dropFirst()
            guard let digits = scanner.digits(), digits.count <= 2 else { return nil }
            return Int(digits)
        }) {
            numbers.append(next)
        }
        return numbers.isEmpty ? nil : numbers
    }
}
