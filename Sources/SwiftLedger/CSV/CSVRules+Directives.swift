// MARK: - Rules that say how to read the data

import Foundation

extension CSVRules {
    /// Reads `word ARGUMENT` when `word` is a rule about reading the data
    /// rather than a field assignment, and says whether it was one.
    ///
    /// - Throws: `LedgerError.parseError` at `line` for an argument hledger
    ///   refuses, a second `source` rule, or a `source` or `archive` rule
    ///   naming a command, which SwiftLedger never runs.
    mutating func readDirective(_ word: String, _ argument: String, line: Int) throws -> Bool {
        switch word {
        case "source", "archive": try readSource(word, argument, line: line)
        case "separator": separator = Self.separator(argument) ?? separator
        case "encoding": encoding = try Self.encoding(argument, line: line)
        case "skip": skip = try skip ?? Self.count(argument, of: word, line: line, isPositive: false)
        case "date-format": dateFormat = argument
        case "timezone": timeZone = try Self.timeZone(argument, line: line)
        case "decimal-mark": decimalMark = try Self.decimalMark(argument, line: line)
        default: return try readRecordDirective(word, argument, line: line)
        }
        return true
    }

    /// Reads a rule about the records as a whole: their order, the kind of
    /// balance assertion they make, and a top-level `merge` or `end`.
    private mutating func readRecordDirective(_ word: String, _ argument: String, line: Int) throws -> Bool {
        switch word {
        case "newest-first": newestFirst = true
        case "intra-day-reversed": intraDayReversed = true
        case "balance-type": balanceType = try Self.balanceType(argument, line: line)
        case "merge": merge = try Self.count(argument, of: word, line: line)
        case "end": end = true
        default: return false
        }
        return true
    }

    /// `source PATTERN` names the data a rules file reads, once; `archive`
    /// asks `hledger import` to move it away afterwards, which reading never
    /// does. Text after a `#` with a space before it is a comment.
    private mutating func readSource(_ word: String, _ argument: String, line: Int) throws {
        var pattern = argument[...]
        let comment = pattern.indices.first { pattern[$0] == "#" && pattern[..<$0].last?.isWhitespace != false }
        if let comment {
            pattern = pattern[..<comment]
        }
        guard !pattern.contains("|") else {
            throw LedgerError.parseError(
                line: line,
                message: "This \(word) rule names a command, and SwiftLedger never runs one: \(argument)",
            )
        }
        guard word == "source" else { return }
        guard source == nil else {
            throw LedgerError.parseError(
                line: line,
                message: "only one source rule is allowed, but this is another one. To read several data files, "
                    + "use one rules file for each (they can share common rules with include)",
            )
        }
        let path = pattern.trimmingCharacters(in: .whitespaces)
        if !path.isEmpty { source = (path, line) }
    }

    /// `tab` or `space` in any case, or else the first character of the
    /// value, as hledger 2.0 reads a longer one: `separator ;;` splits on
    /// `;`. No value leaves the separator the data's extension implies.
    private static func separator(_ argument: String) -> Character? {
        switch argument.lowercased() {
        case "tab": "\t"
        case "space": " "
        default: argument.first
        }
    }

    /// `skip N` or `merge N`, a number of records, 1 when none is written.
    /// hledger 2.0 reads the number as Haskell reads a whole number, so
    /// `(2)`, `- 1`, `0x2` and `02` are numbers and `+1` is none, and takes
    /// no number below 1 but where a top-level `skip` reads no header: there
    /// a negative one skips nothing, which `isPositive` false says.
    static func count(_ argument: String, of word: String, line: Int, isPositive: Bool = true) throws -> Int {
        guard !argument.isEmpty else { return 1 }
        guard let count = wholeNumber(argument[...]), count >= 1 || !isPositive else {
            throw LedgerError.parseError(
                line: line, message: "\(word)'s argument should be a number of lines, or nothing (not \"\(argument)\")",
            )
        }
        return max(count, 0)
    }

    /// `text` as Haskell's `read` reads an `Int`: in any parentheses, with a
    /// `-` and spaces in front, in decimal or as a `0x`, `0o` or `0b`
    /// literal, wrapping round past the largest `Int` as Haskell's does.
    private static func wholeNumber(_ text: Substring) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("("), trimmed.hasSuffix(")") { return wholeNumber(trimmed.dropFirst().dropLast()) }
        var rest = trimmed[...]
        let isNegative = rest.first == "-"
        if isNegative { rest = rest.dropFirst().drop { $0.isWhitespace || $0.isNewline } }
        let radixes: [Character: Int] = ["x": 16, "o": 8, "b": 2]
        var radix = 10
        let prefix = rest.count > 2 && rest.first == "0" ? rest.dropFirst().first?.lowercased().first : nil
        if let named = prefix.flatMap({ radixes[$0] }) { (radix, rest) = (named, rest.dropFirst(2)) }
        guard !rest.isEmpty else { return nil }
        var value = 0
        for character in rest {
            guard character.isASCII, let digit = character.hexDigitValue, digit < radix else { return nil }
            value = value &* radix &+ digit
        }
        return isNegative ? 0 &- value : value
    }

    private static func decimalMark(_ argument: String, line: Int) throws -> Character {
        guard argument == "." || argument == "," else {
            throw LedgerError.parseError(
                line: line, message: "decimal-mark's argument should be \".\" or \",\" (not \"\(argument)\")",
            )
        }
        return Character(argument)
    }

    private static func balanceType(_ argument: String, line: Int) throws -> BalanceAssertionOperator {
        guard let type = BalanceAssertionOperator(rawValue: argument) else {
            throw LedgerError.parseError(
                line: line, message: "balance-type \"\(argument)\" is invalid. Use =, ==, =* or ==*.",
            )
        }
        return type
    }

    /// The zone names hledger reads, besides a `+HHMM` or `-HHMM` offset.
    private static let zoneOffsets: [String: Int] = [
        "UTC": 0, "GMT": 0, "EST": -5, "EDT": -4, "CST": -6, "CDT": -5, "MST": -7, "MDT": -6, "PST": -8, "PDT": -7,
    ]

    static func timeZone(_ argument: String, line: Int) throws -> TimeZone {
        if let hours = zoneOffsets[argument.uppercased()], let zone = TimeZone(secondsFromGMT: hours * 3600) {
            return zone
        }
        let digits = argument.dropFirst()
        let sign = argument.first == "-" ? -1 : argument.first == "+" ? 1 : 0
        let offset = digits.count == 4 && digits.allSatisfy(\.isASCIIDigit) ? Int(digits) : nil
        let seconds = offset.map { sign * ($0 / 100 * 3600 + $0 % 100 * 60) }
        if sign != 0, let seconds, let zone = TimeZone(secondsFromGMT: seconds) { return zone }
        throw LedgerError.parseError(line: line, message: "could not parse time zone: \(argument)")
    }

    /// The encodings hledger names, by the IANA name Core Foundation knows
    /// each one by: `cp1250` to `cp1258` are Windows code pages, the other
    /// `cpNNN` names IBM ones.
    private static func encoding(_ argument: String, line: Int) throws -> String.Encoding {
        var name = argument.lowercased()
        if name.hasPrefix("cp"), let page = Int(name.dropFirst(2)) {
            name = (1250 ... 1258).contains(page) ? "windows-\(page)" : page == 932 ? "shift_jis" : "ibm\(page)"
        }
        name = ["latin1": "iso-8859-1", "shift-jis": "shift_jis", "jis-x-0208": "iso-2022-jp"][name] ?? name
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else {
            throw LedgerError.parseError(line: line, message: "Invalid encoding: \(argument)")
        }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }
}
