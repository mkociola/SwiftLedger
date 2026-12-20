// MARK: - Reading the lines at the top level that no other branch reads

import Foundation

extension JournalParser {
    /// Reads the line at `index`, which no earlier branch of `parse` read, for
    /// what it declares, and refuses one hledger refuses.
    ///
    /// At the margin the line is a directive. It is read for the style, mark
    /// or year it states (`declare(from:into:year:)`), which refuses what
    /// hledger cannot read, and then refused if it opens with no word hledger
    /// reads at all (`requireKnownDirective`), in that order, so that `yearx
    /// 2024` is refused as the year line hledger stops in.
    ///
    /// An indented line only reaches the top level of `parse` from outside
    /// every dated entry, since `parseTransaction` takes the ones under a
    /// header and stops at the first blank or whitespace-only line. Out here
    /// it is the subdirective of a block above it, or it belongs to nothing.
    /// The most common line of the second kind is a posting a blank line cut
    /// off from its entry, often one of nothing but spaces that an editor
    /// left in the middle of the entry. Kept as a directive, that posting was
    /// left out of every report without a word, where hledger refuses the
    /// file at the line (issue #92), so the parser refuses it too. A
    /// subdirective is read only under a `commodity` block, where a `format`
    /// line states the style and hledger refuses one with no sample amount
    /// or with text after it (issue #106). Under every other block hledger
    /// skips what it does not know, `format` included, and so does the
    /// parser; read there, a `format` line under an `account` block declared
    /// that account's commodity style (issue #111). An `assert` rule, and
    /// the `skip` line under one, is read to refuse what hledger 2.0 refuses
    /// (`AssertRule`), and kept as written.
    func declare(
        at index: Int, in lines: [String], into style: inout JournalStyleCollector, year: inout YearScope,
    ) throws {
        let line = Self.directive(lines[index])
        // A `!` or `@` at the margin keeps the line at the margin, so `! Y
        // 2021` under an `account` line is refused, as hledger refuses it,
        // rather than read as a subdirective.
        guard let first = lines[index].unicodeScalars.first, first == " " || first == "\t" else {
            try declare(from: line, into: &style, year: &year)
            if AssertRule.isRule(line) { _ = try AssertRule(line: line) }
            try requirePriceDirective(line, year: year.current, lineNumber: index + 1, style: style)
            try requireLedgerDirective(line, lineNumber: index + 1, style: style)
            try requireKnownDirective(lines[index], lineNumber: index + 1)
            return
        }
        guard let owner = indentedLineOwner(at: index, in: lines, scan: &style.blockScan) else {
            throw LedgerError.parseError(
                line: index + 1,
                message: "This indented line belongs to no entry or directive above it",
            )
        }
        if owner.keyword == "commodity" {
            try declareFormat(from: line, into: &style)
            try requireFormatSymbol(line, under: owner.line, style: style)
        }
        if owner.keyword == "~" || owner.keyword == "=" {
            let isAutomated = owner.keyword == "="
            let account = try requireRulePosting(line, lineNumber: index + 1, isAutomated: isAutomated, style: style)
            if isAutomated, let account { style.ruleAccounts.insert(account) }
        }
        if owner.keyword == "assert" {
            var rule = try AssertRule(line: owner.line)
            try rule.read(indented: line)
        }
    }

    /// Refuses a file whose last line holds nothing but spaces and has no
    /// newline after it, as hledger 2.0 refuses it, unless the line is under
    /// an `account`, `commodity`, `payee` or `tag` block, whose reading of
    /// subdirectives takes it.
    func requireNewline(afterWhitespaceLineOf lines: [String], endsInNewline: Bool) throws {
        guard !endsInNewline, let last = lines.last, !last.isEmpty, last.allSatisfy(\.isWhitespace) else { return }
        if let owner = indentedLineOwner(at: lines.count - 1, in: lines),
           !["~", "=", "assert"].contains(owner.keyword) { return }
        throw LedgerError.parseError(line: lines.count, message: "unexpected end of input, expecting newline")
    }

    /// Refuses a `format` line whose sample is in another commodity than
    /// the `commodity` line above it names, as hledger refuses it: kept, the
    /// style it states would be another commodity's than the block's.
    private func requireFormatSymbol(_ line: String, under block: String, style: JournalStyleCollector) throws {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // Under a `commodity` block hledger 2.0 reads `format` as a keyword
        // wherever a line opens with it, so `format5` is one it stops at.
        if trimmed.hasPrefix("format"), let next = trimmed.dropFirst(6).first, !next.isWhitespace {
            throw LedgerError.unreadableDirective(trimmed, reason: "unexpected '\(next)' after format")
        }
        guard trimmed.hasPrefix("format"), trimmed.dropFirst(6).first?.isWhitespace == true else { return }
        let sample = splitPostingComment(String(trimmed.dropFirst(6))).0?.trimmingCharacters(in: .whitespaces) ?? ""
        let named = CommodityAliases.commodity(declaredBy: block).name
        guard let format = try? parseShapedAmount(sample, lineNumber: 0, in: style, isSample: true).amount.commodity,
              format != named else { return }
        throw LedgerError.unreadableDirective(
            trimmed, reason: "commodity directive symbol \"\(named)\" and format directive symbol \"\(format)\" "
                + "should be the same",
        )
    }

    /// The keyword of the block that owns the indented line at `index`, read
    /// upwards from the line above it, or `nil` when no block above it takes
    /// indented lines.
    ///
    /// The indented lines above are the block's own and are passed over, an
    /// indented comment among them. A blank line ends every block, and so
    /// does any other line at the margin, a full-line comment included, the
    /// first of which is the line that opened the block. A line of nothing
    /// but spaces ends an entry, as it ends a dated one, but not a directive's
    /// block, which hledger reads straight past it.
    func indentedLineOwner(at index: Int, in lines: [String]) -> (keyword: String, line: String)? {
        var crossedWhitespaceLine = false
        for line in lines[..<index].reversed() {
            if line.isEmpty { return nil }
            guard let first = line.unicodeScalars.first, first == " " || first == "\t" else {
                let keyword = blockKeyword(of: line, acrossWhitespaceLine: crossedWhitespaceLine)
                return keyword.map { ($0, Self.directive(line)) }
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { crossedWhitespaceLine = true }
        }
        return nil
    }

    /// The keyword of the block a line at the margin opens, `~` or `=` for
    /// the entry forms, or `nil` when it opens none, as hledger reads them.
    ///
    /// The `account`, `commodity`, `payee` and `tag` directives take
    /// subdirectives on the lines below them. A periodic (`~`) or automated
    /// (`=`) entry takes postings, and ends at a whitespace-only line as a
    /// dated entry does, and so does an `assert` rule, which takes `skip`
    /// lines (`AssertRule.read(indented:)`). A `commodity` line that states a sample amount is the
    /// one-line form, complete on its line, and hledger refuses an indented
    /// line under it; a digit inside a quoted symbol, `commodity "AAPL 2"`,
    /// names the commodity and states nothing, and so does a digit outside
    /// ASCII, `commodity m²`, which hledger never reads as part of a number.
    /// A dated header is not in the list: `parseTransaction` has taken every
    /// line it owns, so the walk up reaches one only across the line that
    /// ended it.
    func blockKeyword(of written: String, acrossWhitespaceLine: Bool) -> String? {
        let line = Self.directive(written)
        if line.hasPrefix("~") || line.hasPrefix("=") { return acrossWhitespaceLine ? nil : String(line.prefix(1)) }
        if AssertRule.isRule(line) { return acrossWhitespaceLine ? nil : "assert" }
        // Ledger's `python` takes the code indented under it, which hledger
        // reads past.
        if line.hasPrefix("python"), line.dropFirst(6).first?.isWhitespace != false { return "python" }
        guard let keyword = ["account", "commodity", "payee", "tag"].first(where: {
            line.hasPrefix($0) && [" ", "\t"].contains(line.dropFirst($0.count).first)
        }) else { return nil }
        guard keyword == "commodity" else { return keyword }
        let (sample, _) = splitPostingComment(String(line.dropFirst(keyword.count)))
        return (sample ?? "").firstIndex(outsideQuotes: { ("0" ... "9").contains($0) }) == nil ? keyword : nil
    }

    /// Refuses the `account` line at `index` when the first `type:` tag of
    /// its comment and of the comment lines straight under it names no
    /// type, as hledger refuses it. hledger reads those lines alone, up to
    /// the first other line, a subdirective or a line of nothing but spaces
    /// included, and reads the type where it is needed
    /// (`Ledger.detailedType(of:)`).
    func requireAccountType(at index: Int, in lines: [String]) throws {
        let comments = lines.dropFirst(index + 1).prefix(while: \.isIndentedTagLine).map { String($0.commentText) }
        let comment = splitInlineComment(lines[index]).1
        _ = try DetailedAccountType.declared(in: [comment ?? ""] + comments, directive: lines[index])
    }
}
