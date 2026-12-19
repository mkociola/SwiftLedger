// MARK: - P lines

extension JournalParser {
    /// Refuses a `P` line hledger 2.0 refuses: one with no date it can read,
    /// or a time of day it cannot, no commodity symbol after them, or no
    /// price after the symbol it can read as an amount.
    ///
    /// SwiftLedger keeps a `P` line as it came and reads no price from it,
    /// but a line hledger stops at is a typo that changed what the file
    /// says, so it is refused here too. hledger reads the price as one
    /// amount, with no expression, and nothing past its number: a sign, a
    /// symbol in front, a sign after it, and the number, held to the
    /// declared decimal mark (`requirePrice(_:in:style:)`).
    func requirePriceDirective(_ line: String, year: Int?, lineNumber: Int, style: JournalStyleCollector) throws {
        guard line.first == "P" else { return }
        var rest = line.dropFirst().drop { $0 == " " || $0 == "\t" }
        _ = try Self.consumeDate(&rest, year: year, lineNumber: lineNumber)
        guard rest.first.map({ $0 == " " || $0 == "\t" }) == true else {
            throw LedgerError.unreadableDirective(line, reason: "it needs a space after the date")
        }
        rest = rest.drop { $0 == " " || $0 == "\t" }
        // A time of day may follow the date, as in `P 2024-01-01 12:00:00`,
        // with two digits each, seconds if any, and a zone, `+0100`.
        let time = rest.prefix { !$0.isWhitespace }
        if rest.first.map(Self.isDigit) == true, time.contains(":") {
            guard time.wholeMatch(of: /([01]\d|2[0-3]):[0-5]\d(:[0-5]\d)?([+-]\d{4})?/) != nil else {
                throw LedgerError.unreadableDirective(line, reason: "its time of day \(time) is not one hledger reads")
            }
            rest = rest.dropFirst(time.count).drop { $0 == " " || $0 == "\t" }
        }
        let symbol = try Self.quotedSymbol(opening: rest, line: line)
            ?? rest.prefix { !$0.isWhitespace && !Self.isDigit($0) && !"-+.;@*{}=".contains($0) }
        // hledger reads `A(`, `/` and `,` as symbols here, and wants a space
        // after the symbol, so `A- $10` is refused.
        guard !symbol.isEmpty, symbol != "\"", rest.dropFirst(symbol.count).first?.isWhitespace != false else {
            throw LedgerError.unreadableDirective(line, reason: "it needs a commodity symbol after the date")
        }
        guard rest.dropFirst(symbol.count).prefix(while: { $0 != ";" }).contains(where: Self.isDigit) else {
            throw LedgerError.unreadableDirective(line, reason: "it needs a price after the commodity symbol")
        }
        try requirePrice(rest.dropFirst(symbol.count).drop(while: \.isWhitespace), in: line, style: style)
    }

    /// Refuses `price` when it does not open with an amount hledger reads:
    /// `( $2)` writes a symbol `(` and then no number, and `--2` two signs.
    /// A symbol may hold any character but a space, a digit, a sign, a point
    /// and a `;`, so `($2)` is two of `($` and `€,5` five of `€,`, as hledger
    /// reads them.
    private func requirePrice(_ price: Substring, in line: String, style: JournalStyleCollector) throws {
        var rest = price
        if let sign = rest.first, "+-".contains(sign) { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        let symbol = try Self.quotedSymbol(opening: rest, line: line)
            ?? rest.prefix { !$0.isWhitespace && !Self.isDigit($0) && !"-+.;".contains($0) }
        rest = rest.dropFirst(symbol.count).drop(while: \.isWhitespace)
        if !symbol.isEmpty, let sign = rest.first, "+-".contains(sign) { rest = rest.dropFirst() }
        var number = rest.prefix { Self.isDigit($0) || ".,".contains($0) || Self.onlyGroups($0) }
        while let last = number.last, Self.onlyGroups(last) {
            number = number.dropLast()
        }
        let reason = "its price \(price.trimmingCharacters(in: .whitespaces)) is not an amount hledger reads"
        guard number.first.map(Self.isDigit) == true || number.first == "." else {
            throw LedgerError.unreadableDirective(line, reason: reason)
        }
        let declared = style.declaredDecimalMark(for: symbol.isEmpty ? nil : String(symbol)).map {
            DeclaredMark(mark: $0, isStrict: style.decimalMarkDirective != nil)
        }
        do {
            _ = try Self.scanNumber(String(number), declared: declared, raw: String(number))
        } catch {
            throw LedgerError.unreadableDirective(line, reason: reason)
        }
    }

    /// The quoted symbol `text` opens with, quotes included, or `nil` when it
    /// opens with none. A quote with no partner is refused, as hledger
    /// refuses it, where slicing up to a partner that is not there would trap.
    private static func quotedSymbol(opening text: Substring, line: String) throws -> Substring? {
        guard text.first == "\"" else { return nil }
        guard let closing = text.dropFirst().firstIndex(of: "\"") else {
            throw LedgerError.unreadableDirective(line, reason: "its quoted commodity symbol has no closing quote")
        }
        return text[...closing]
    }
}
