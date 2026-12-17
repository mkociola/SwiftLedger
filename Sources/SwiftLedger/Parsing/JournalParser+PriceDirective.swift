// MARK: - P lines

extension JournalParser {
    /// Refuses a `P` line hledger 2.0 refuses: one with no date it can read,
    /// no commodity symbol after the date, or no number after the symbol.
    ///
    /// SwiftLedger keeps a `P` line as it came and reads no price from it,
    /// but a line hledger stops at is a typo that changed what the file
    /// says, so it is refused here too. Past the number hledger reads
    /// little, so this asks no more of the line than a digit somewhere after
    /// the symbol.
    func requirePriceDirective(_ line: String, year: Int?, lineNumber: Int) throws {
        guard line.first == "P" else { return }
        var rest = line.dropFirst().drop { $0 == " " || $0 == "\t" }
        _ = try Self.consumeDate(&rest, year: year, lineNumber: lineNumber)
        rest = rest.drop { $0 == " " || $0 == "\t" }
        // A time of day may follow the date, as in `P 2024-01-01 12:00:00`.
        if rest.first.map(Self.isDigit) == true, rest.prefix(while: { !$0.isWhitespace }).contains(":") {
            rest = rest.drop { !$0.isWhitespace }.drop { $0 == " " || $0 == "\t" }
        }
        let symbol = rest.first == "\""
            ? rest.prefix(through: rest.dropFirst().firstIndex(of: "\"") ?? rest.endIndex)
            : rest.prefix { !$0.isWhitespace && !Self.isDigit($0) && !"-+.,;@*/()".contains($0) }
        guard !symbol.isEmpty, symbol != "\"" else {
            throw LedgerError.unreadableDirective(line, reason: "it needs a commodity symbol after the date")
        }
        guard rest.dropFirst(symbol.count).prefix(while: { $0 != ";" }).contains(where: Self.isDigit) else {
            throw LedgerError.unreadableDirective(line, reason: "it needs a price after the commodity symbol")
        }
    }
}
