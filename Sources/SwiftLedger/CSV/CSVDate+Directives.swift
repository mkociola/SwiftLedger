import Foundation

/// The `date-format` directives, read as Haskell's `time` library reads
/// them, which is what hledger's manual points to.
extension CSVDate {
    /// How a number is padded to its width: `%-m` not at all, so it takes
    /// any digits, `%_m` with spaces and `%0m` with zeros. A number with no
    /// width takes any digits however it is padded.
    private enum Padding {
        case none, spaces, zeros
    }

    /// A numeric directive: the digits it takes, whether a minus sign may
    /// lead them, and how it is padded where the format says nothing.
    private struct Number {
        var width: Int?
        var signed = false
        var padding = Padding.zeros
        var field: WritableKeyPath<CSVDate, Int?>?
        /// The values it reads, where they are checked though another
        /// directive names the day: a week of the year.
        var range: ClosedRange<Int>?
    }

    private nonisolated(unsafe) static let numbers: [Character: Number] = [
        "Y": Number(signed: true), "G": Number(signed: true), "s": Number(signed: true, field: \.epoch),
        "C": Number(signed: true, field: \.century), "f": Number(signed: true, field: \.century),
        "y": Number(width: 2, field: \.yearOfCentury), "g": Number(width: 2, field: \.yearOfCentury),
        "m": Number(width: 2, field: \.month), "d": Number(width: 2, field: \.day),
        "e": Number(width: 2, padding: .spaces, field: \.day), "j": Number(width: 3, field: \.dayOfYear),
        "H": Number(width: 2, field: \.hour), "k": Number(width: 2, padding: .spaces, field: \.hour),
        "I": Number(width: 2, field: \.hour12), "l": Number(width: 2, padding: .spaces, field: \.hour12),
        "M": Number(width: 2, field: \.minute), "S": Number(width: 2, field: \.second),
        "V": Number(width: 2, field: \.isoWeek, range: 1 ... 53),
        "U": Number(width: 2, field: \.sundayWeek, range: 0 ... 53),
        "W": Number(width: 2, field: \.mondayWeek, range: 0 ... 53), "u": Number(width: 1), "w": Number(width: 1),
    ]

    /// The directives that stand for several.
    private static let compounds: [Character: Substring] = [
        "T": "%H:%M:%S", "X": "%H:%M:%S", "R": "%H:%M", "D": "%m/%d/%y", "x": "%m/%d/%y", "F": "%Y-%m-%d",
        "r": "%I:%M:%S %p", "c": "%a %b %e %H:%M:%S %Z %Y",
    ]

    /// What is left of a format and of a field where no reading was found,
    /// which no later search looks through again. The format is one with
    /// its compounds written out (`writingOutCompounds(_:)`), so what is
    /// left of it is told by its length alone.
    struct DeadEnd: Hashable {
        var formatLength: Int
        var inputLength: Int
    }

    /// The directives a format may hold. A format is a line of a rules file,
    /// which anyone may have written, and each directive is a call deep.
    private static let directiveLimit = 64

    /// Every way `input` reads against `format` to its end, with what each
    /// sets, up to `limit` of them. A directive may be modified by `-`, `_`
    /// or `0`, then by `E`, which changes nothing here.
    ///
    /// Whether the rest of a field reads against the rest of a format does
    /// not depend on what was read before them, so a pair found to read no
    /// way is kept in `deadEnds` and never searched twice. Without that a
    /// field that fails a format of several `%Y` is tried under every split
    /// of its digits, which a field of sixty digits never finishes.
    func parses(
        _ format: Substring, _ input: Substring, limit: Int, deadEnds: inout Set<DeadEnd>, depth: Int = 0,
    ) -> [CSVDate] {
        var format = format
        var input = input
        // Plain text and spaces are stepped over in a loop, so that only a
        // directive takes a call.
        while let next = format.first, next != "%" {
            format = format.dropFirst()
            if next == " " {
                let spaces = input.prefix(while: \.isWhitespace)
                guard !spaces.isEmpty else { return [] }
                input = input.dropFirst(spaces.count)
            } else {
                guard input.first == next else { return [] }
                input = input.dropFirst()
            }
        }
        guard !format.isEmpty else { return input.isEmpty ? [self] : [] }
        let deadEnd = DeadEnd(formatLength: format.utf8.count, inputLength: input.utf8.count)
        guard depth < Self.directiveLimit, !deadEnds.contains(deadEnd) else { return [] }
        format = format.dropFirst()
        guard let (padding, letter) = Self.directive(&format) else { return [] }
        var found: [CSVDate] = []
        for (read, rest) in readings(of: letter, padding, input) where found.count < limit {
            found += read.parses(format, rest, limit: limit - found.count, deadEnds: &deadEnds, depth: depth + 1)
        }
        if found.isEmpty { deadEnds.insert(deadEnd) }
        return found
    }

    /// `format` with each directive that stands for several, `%F`, written
    /// out as the directives it stands for, none of which stands for more.
    static func writingOutCompounds(_ format: String) -> String {
        var written = ""
        var rest = format[...]
        while let percent = rest.firstIndex(of: "%") {
            written += rest[..<percent]
            var after = rest[rest.index(after: percent)...]
            guard let (_, letter) = directive(&after) else { break }
            written += compounds[letter] ?? rest[percent ..< after.startIndex]
            rest = after
        }
        return written + rest
    }

    /// The directive `format` opens with, after a `%`, with how it pads
    /// its number, and the format past it.
    private static func directive(_ format: inout Substring) -> (Padding?, Character)? {
        let padding: Padding? = switch format.first {
        case "-": Padding.none
        case "_": .spaces
        case "0": .zeros
        default: nil
        }
        if padding != nil { format = format.dropFirst() }
        if format.first == "E" { format = format.dropFirst() }
        guard let letter = format.first else { return nil }
        format = format.dropFirst()
        return (padding, letter)
    }

    /// The ways the directive `letter` reads the start of `input`, and what
    /// each leaves.
    private func readings(of letter: Character, _ padding: Padding?, _ input: Substring) -> [(CSVDate, Substring)] {
        if let number = Self.numbers[letter] {
            return Self.digits(of: number, padding ?? number.padding, input).compactMap { value, rest in
                var read = self
                return read.set(letter, value, number) ? (read, rest) : nil
            }
        }
        var read = self
        var rest = input
        switch letter {
        case "b", "h", "B":
            read.month = Self.name(&rest, in: letter == "B" ? DateScanner.months : DateScanner.months.map(\.short))
        case "a", "A":
            let days = DateScanner.weekdays
            read.weekday = Self.name(&rest, in: letter == "A" ? days : days.map(\.short))
        case "p", "P": read.isAfternoon = Self.name(&rest, in: ["am", "pm"]).map { $0 == 2 }
        case "z", "Z": read.zoneOffset = letter == "z" && padding != nil ? nil : Self.zone(&rest, named: letter == "Z")
        case "q", "Q": return Self.fractions(of: input, dotted: letter == "Q").map { (self, $0) }
        case "%": return input.first == "%" ? [(self, input.dropFirst())] : []
        default: return []
        }
        // Each of those reads something or nothing, and leaves no more
        // than it found where it reads nothing.
        return rest.startIndex == input.startIndex ? [] : [(read, rest)]
    }

    /// Sets what `letter` reads as `value`, and says whether it may: a day
    /// or a week out of its range is no reading.
    private mutating func set(_ letter: Character, _ value: Int, _ number: Number) -> Bool {
        if let field = number.field, number.range?.contains(value) ?? true {
            self[keyPath: field] = value
        } else if letter == "Y" || letter == "G" {
            // Rounded down, and worked out without a step that could pass
            // the largest `Int`, which a year of nineteen digits would.
            century = value >= 0 ? value / 100 : (value + 1) / 100 - 1
            yearOfCentury = (value % 100 + 100) % 100
        } else if letter == "u", (1 ... 7).contains(value) {
            weekday = value
        } else if letter == "w", (0 ... 6).contains(value) {
            weekday = value == 0 ? 7 : value
        } else {
            return false
        }
        return true
    }

    /// The numbers `number` reads at the start of `input`, one for each
    /// count of digits it may take, and what each leaves.
    private static func digits(of number: Number, _ padding: Padding, _ input: Substring) -> [(Int, Substring)] {
        var input = input
        if padding == .spaces { input = input.drop(while: \.isWhitespace) }
        let sign = number.signed && input.first == "-" ? -1 : 1
        if sign < 0 { input = input.dropFirst() }
        let counts = switch (number.width, padding) {
        case let (width?, .zeros): width ... width
        case let (width?, .spaces): 1 ... width
        default: 1 ... Int.max
        }
        // The value is built up a digit at a time and the run cut where it
        // passes the largest `Int`, so that a field of a thousand digits is
        // read through once rather than once for each count.
        var found: [(Int, Substring)] = []
        var value = 0
        var count = 0
        for index in input.indices {
            guard let digit = input[index].wholeNumberValue, input[index].isASCIIDigit else { break }
            let (tens, overflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, past) = tens.addingReportingOverflow(digit)
            count += 1
            guard !overflow, !past, count <= counts.upperBound else { break }
            value = sum
            if counts.contains(count) { found.append((sign * value, input[input.index(after: index)...])) }
        }
        return found
    }

    /// What `%q` leaves, any digits taken, or `%Q`, nothing or a point and
    /// any digits after it.
    private static func fractions(of input: Substring, dotted: Bool) -> [Substring] {
        var digits = input
        if dotted {
            guard input.first == "." else { return [input] }
            digits = input.dropFirst()
        }
        let run = digits.prefix(while: \.isASCIIDigit)
        return (dotted ? [input] : []) + (0 ... run.count).map { digits.dropFirst($0) }
    }

    /// The number, from 1, of the name `input` opens with, in any case.
    private static func name(_ input: inout Substring, in names: [String]) -> Int? {
        guard let index = names.firstIndex(where: { input.prefix($0.count).lowercased() == $0 }) else { return nil }
        input = input.dropFirst(names[index].count)
        return index + 1
    }

    /// The zone names hledger reads after `%Z`, as they are written, and
    /// their offsets in hours.
    private static let zoneNames: [String: Int] = [
        "UTC": 0, "UT": 0, "GMT": 0, "EST": -5, "EDT": -4, "CST": -6, "CDT": -5, "MST": -7, "MDT": -6,
        "PST": -8, "PDT": -7,
    ]

    /// The offset, in seconds, of `+HHMM`, `-HHMM`, `+HH:MM` or `-HH:MM`,
    /// or, where `named`, of a zone name or a military zone letter, `A` to
    /// `Z` without `J`, in any case.
    private static func zone(_ input: inout Substring, named: Bool) -> Int? {
        let letters = input.prefix(while: \.isLetter)
        if named, !letters.isEmpty {
            let hours = letters.count == 1 ? militaryZone(letters.uppercased()) : zoneNames[String(letters)]
            if hours != nil { input = input.dropFirst(letters.count) }
            return hours.map { $0 * 3600 }
        }
        guard let sign = ["+": 1, "-": -1][input.first.map(String.init) ?? ""] else { return nil }
        let rest = input.dropFirst()
        let colon = rest.dropFirst(2).first == ":"
        let digits = rest.prefix(2) + rest.dropFirst(colon ? 3 : 2).prefix(2)
        guard digits.count == 4, digits.allSatisfy(\.isASCIIDigit), let hours = Int(digits.prefix(2)),
              let minutes = Int(digits.suffix(2)) else { return nil }
        input = rest.dropFirst(colon ? 5 : 4)
        return sign * (hours * 3600 + minutes * 60)
    }

    private static func militaryZone(_ letter: String) -> Int? {
        guard let scalar = letter.unicodeScalars.first?.value, letter != "J" else { return nil }
        let index = Int(scalar) - Int(("A" as Unicode.Scalar).value)
        return switch index {
        case 0 ... 8: index + 1
        case 10 ... 12: index
        case 13 ... 24: 12 - index
        case 25: 0
        default: nil
        }
    }
}

private extension String {
    var short: String {
        String(prefix(3))
    }
}
