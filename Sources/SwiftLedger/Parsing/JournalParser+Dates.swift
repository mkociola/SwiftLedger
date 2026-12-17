// MARK: - Dates

extension JournalParser {
    /// Whether a line outside a transaction opens one.
    ///
    /// hledger reads every line that opens with a digit as an entry, and
    /// refuses the file when the date it then reads is no date. Waiting for a
    /// date of one fixed shape instead kept `2024/1/5 Rent` as a directive,
    /// and the postings under it with it, so the entry fell out of every
    /// balance without a word (issue #36). Opening on the digit sends a date
    /// that cannot be read to `consumeDates`, which says so.
    func startsWithDate(_ str: String) -> Bool {
        str.first.map(Self.isDigit) ?? false
    }

    /// Reads the dates a transaction header opens with, the secondary one
    /// after an `=` included, and leaves `rest` at what follows them.
    ///
    /// A date is written as hledger writes one: year, month and day with the
    /// same `-`, `/` or `.` between them, `2024-01-05`, `2024/1/5` or
    /// `2024.01.05`, or month and day alone, `1/5`. The year a short date
    /// leaves out is the one the last `Y` or `year` line set, `year`, or the
    /// current year when no line has, which is hledger's reading; a short
    /// secondary date takes the primary date's year instead. A rebuilt entry
    /// is still written `YYYY-MM-DD`, and an untouched one keeps its own
    /// spelling in `sourceText`.
    ///
    /// The dates have to end where the header's next field can begin, at a
    /// space, a tab or the end of the line, so `2024-01-08x` is refused
    /// rather than read as a date and a description of `x`, as hledger
    /// refuses it. The secondary date follows an `=` that follows the primary
    /// date directly, and follows the `=` directly, as hledger reads it:
    /// `2024-01-08 = 01-10 Rent` has no secondary date and is described
    /// `= 01-10 Rent`, and `2024-01-08= 01-10 Rent` is refused at the space.
    /// Both used to read a secondary date across the gaps (issue #119).
    func consumeDates(_ rest: inout Substring, year: Int?, lineNumber: Int) throws -> (JournalDate, JournalDate?) {
        let date = try Self.consumeDate(&rest, year: year, lineNumber: lineNumber)
        var auxDate: JournalDate?
        if rest.first == "=" {
            rest = rest.dropFirst()
            auxDate = try Self.consumeDate(&rest, year: date.year, lineNumber: lineNumber)
        }
        guard rest.first.map({ $0 == " " || $0 == "\t" }) ?? true else {
            throw LedgerError.parseError(line: lineNumber, message: "Expected a space after the date, got '\(rest)'")
        }
        return (date, auxDate)
    }

    /// Reads one date off the front of `text`, leaving `text` past it.
    ///
    /// A posting's `date:` tag and `[date]` brackets are read through this
    /// too, so they take and refuse the same dates a header does.
    static func consumeDate(_ text: inout Substring, year: Int?, lineNumber: Int) throws -> JournalDate {
        let start = text
        var parts: [Substring] = []
        var separators: Set<Character> = []
        while true {
            let digits = text.prefix(while: Self.isDigit)
            text = text.dropFirst(digits.count)
            parts.append(digits)
            // A separator belongs to the date only with a digit after it, and
            // a date has three parts at most, so `2024-01-08-` ends the date
            // at the last `-` and leaves it to be refused as what follows.
            guard parts.count < 3, let mark = text.first, "-/.".contains(mark),
                  text.dropFirst().first.map(Self.isDigit) == true
            else { break }
            separators.insert(mark)
            text = text.dropFirst()
        }
        let written = String(start[..<text.startIndex])
        guard parts.count > 1 else {
            throw LedgerError.parseError(line: lineNumber, message: "Expected date, got '\(start)'")
        }
        // A full date's year has four digits or more, and every separator in
        // it is the same one, or hledger refuses it.
        let numbers = parts.compactMap { Int($0) }
        guard separators.count == 1, numbers.count == parts.count, parts.count == 2 || parts[0].count >= 4 else {
            throw LedgerError.invalidDate(written)
        }
        let full = parts.count == 3 ? numbers : [year ?? JournalDate.today.year] + numbers
        return try JournalDate(year: full[0], month: full[1], day: full[2])
    }

    /// ASCII digits only: hledger reads no other digit in a date.
    static func isDigit(_ char: Character) -> Bool {
        char.isASCII && char.isNumber
    }
}
