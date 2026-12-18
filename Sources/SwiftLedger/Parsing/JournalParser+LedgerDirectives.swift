// MARK: - The ledger-cli C and N lines

extension JournalParser {
    /// Refuses a ledger-cli `C` or `N` line hledger 2.0 refuses. hledger
    /// reads both and does nothing with them, and SwiftLedger keeps them as
    /// they came, but a line hledger stops at is a typo that changed what the
    /// file says, so it is refused here too.
    ///
    /// Both want a space or a tab after the letter. `N` then names a
    /// commodity symbol, and `C` an amount, which may carry a cost or a
    /// lot, then `=` and a second amount, of which hledger reads up to the
    /// number, as it reads a `P` line's price: `C 1 a = 2 b` and
    /// `C 1 a = 2 b x` are read, `C 1 a 2 b` and `C 1 a = b` are not.
    func requireLedgerDirective(_ line: String, lineNumber: Int, style: JournalStyleCollector) throws {
        guard let letter = line.first, letter == "C" || letter == "N" else { return }
        let refusal = LedgerError.unreadableDirective(
            line, reason: letter == "N" ? "it takes N SYMBOL" : "it takes C AMOUNT = AMOUNT",
        )
        guard line.dropFirst().first.map({ $0 == " " || $0 == "\t" }) == true else { throw refusal }
        let body = line.dropFirst().drop { $0 == " " || $0 == "\t" }
        if letter == "N" {
            let symbol = try Self.quotedSymbol(opening: body, line: line)
                ?? body.prefix { !$0.isWhitespace && !Self.isDigit($0) && !"-+.;@*{}=".contains($0) }
            guard !symbol.isEmpty else { throw refusal }
            return
        }
        // The `=` outside a lot's braces, which may hold a fixed cost, `{=$2}`.
        var depth = 0
        let equals = body.indices.first { index in
            depth += body[index] == "{" ? 1 : body[index] == "}" ? -1 : 0
            return depth == 0 && body[index] == "="
        }
        guard let equals, body[body.index(after: equals)...].first != "=" else { throw refusal }
        var style = style
        do {
            let (field, _) = try readAnnotation(
                String(body[..<equals]), year: nil, lineNumber: lineNumber, in: &style,
            )
            _ = try parseShapedAmount(field.amount, lineNumber: lineNumber, in: style)
            if let price = field.price { _ = try parseShapedAmount(price, lineNumber: lineNumber, in: style) }
        } catch {
            throw refusal
        }
        // A cost after the second amount has to be an amount too.
        let second = body[body.index(after: equals)...].prefix { $0 != ";" }.replacingOccurrences(of: "@@", with: "@")
        for part in second.split(separator: "@", omittingEmptySubsequences: false) {
            try requirePrice(part.drop { $0 == " " || $0 == "\t" }, in: line, style: style)
        }
    }
}
