// MARK: - The year a date that leaves it out is read in

extension JournalParser {
    /// The year a date written without one is read in, where the parser
    /// stands, and the years the `apply year` blocks open there put aside.
    ///
    /// hledger 2.0 reads `apply year 2010` as a block: it sets the year up to
    /// its `end apply year` line, which brings back the year in force before
    /// it, blocks nest, and a `Y` line inside one sets the year until the
    /// block ends. Like the other directives, the whole of it is handed to a
    /// file an `include` line reads and none of it comes back: a block that
    /// file opens or closes stays in that file (issue #151).
    struct YearScope {
        /// The year the last `Y`, `year` or `apply year` line set, or `nil`
        /// for the current year, which is hledger's reading.
        var current: Int?
        /// The year each open `apply year` block put aside, the outermost
        /// first.
        var outer: [Int?] = []
    }

    /// Reads what a directive line declares for the lines below it: the
    /// display style and decimal mark a `D`, `commodity` or `decimal-mark`
    /// line states, the names an `alias` or `apply account` line books
    /// accounts under, and the year a `Y`, `year` or `apply year` line sets.
    func declare(from line: String, into style: inout JournalStyleCollector, year: inout YearScope) throws {
        try declareFormat(from: line, into: &style)
        try declareAccountNames(from: line, into: &style.accountNames)
        try declareYear(from: line, into: &year)
    }

    /// Reads a `Y`, `year`, `apply year` or `end apply year` line into
    /// `year`, and leaves any other line alone.
    ///
    /// hledger refuses an `end apply year` with no block open, and so does
    /// this, with `LedgerError.unreadableDirective`, as it refuses an
    /// unmatched `end apply account`. It reads `end apply` followed by any
    /// word that starts with `year` as this line.
    private func declareYear(from line: String, into year: inout YearScope) throws {
        let words = line.split(whereSeparator: \.isWhitespace)
        let isYearBlock = words.dropFirst(words.first == "end" ? 2 : 1).first?.hasPrefix("year") == true
        if words.first == "apply", isYearBlock {
            let keyword = line.dropFirst("apply".count).drop { $0 == " " || $0 == "\t" }
            let set = try Self.year(after: keyword.dropFirst("year".count), in: line)
            year.outer.append(year.current)
            year.current = set
        } else if words.first == "end", words.dropFirst().first == "apply", isYearBlock {
            guard let outer = year.outer.popLast() else {
                throw LedgerError.unreadableDirective(line, reason: "no apply year block is open")
            }
            year.current = outer
        } else if let keyword = ["year", "Y"].first(where: line.hasPrefix) {
            year.current = try Self.year(after: line.dropFirst(keyword.count), in: line)
        }
    }

    /// Reads the year that follows the keyword of a `Y`, `year` or `apply
    /// year` line, `text` being what follows the keyword.
    ///
    /// hledger takes every line at the margin that opens with `Y`, and every
    /// one opening with `year`, for this directive, the space before the year
    /// optional, and refuses one it cannot read four digits or more of a year
    /// from. So does this, at the line, with `LedgerError.unreadableDirective`:
    /// kept as a directive nobody reads, `Y 24` would leave every short date
    /// below it in the wrong year. hledger 2.0 passes over whatever follows
    /// the year, so `Y 2024x` sets 2024. The line itself is kept verbatim
    /// like any other.
    private static func year(after text: Substring, in line: String) throws -> Int {
        let digits = text.drop { $0 == " " || $0 == "\t" }.prefix(while: \.isASCIIDigit)
        guard digits.count >= 4, let year = Int(digits) else {
            throw LedgerError.unreadableDirective(line, reason: "it takes a year of four digits or more")
        }
        return year
    }
}
