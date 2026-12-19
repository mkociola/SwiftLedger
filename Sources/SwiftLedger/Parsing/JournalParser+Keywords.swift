// MARK: - Which lines at the margin hledger reads at all

import Foundation

extension JournalParser {
    /// The words a line at the margin may open with and still be a line
    /// hledger reads: its own directives, the ledger-cli directives it
    /// accepts and passes over (`apply fixed`, `bucket`, `capture`,
    /// `check`, `define`, `eval`, `expr`, `python`, `value`), and the `end`
    /// that closes the block forms. A `comment` block is read by
    /// `parse` before this is asked, and so is an `account` line that names
    /// an account; `account` stands here for the nameless line
    /// `parseAccountDirective` leaves alone. Each word is followed by the end
    /// of the line, a space or a tab, as hledger reads them, so
    /// `decimal-markx` opens nothing. Checked against hledger 1.52.4.
    private static let keywords: Set<String> = [
        "A", "account", "alias", "apply", "assert", "bucket", "capture", "check", "commodity", "decimal-mark",
        "define", "end", "eval", "expr", "include", "payee", "python", "tag", "value", "year",
    ]

    /// The directives hledger reads from their first character alone, the
    /// rest of the line following with or without a gap: `Y2024` sets the
    /// year as `Y 2024` does, and `P2024-01-01 $ 1` is a price. `year` is
    /// read the same way, so `year2024` sets the year too. What follows
    /// is read elsewhere: a `D` or `Y` line that cannot be read is refused by
    /// `declare`, and a `P`, `N` or `C` line is kept as it came, once
    /// `requirePriceDirective` and `requireLedgerDirective` have read it.
    private static let letterDirectives: Set<Character> = ["D", "Y", "P", "N", "C"]

    /// A line at the margin with the `!` or `@` in front of it taken off,
    /// or the line as it is.
    ///
    /// hledger 2.0 reads a directive with one `!` or `@` straight in front
    /// of its keyword as the directive, the way ledger-cli writes some of
    /// them: `!apply year 2020` opens a year block that `end apply year`
    /// closes, and `@account Assets:Cash  ; type: C` declares the account.
    /// Every reader of a directive asks for the line through this, and the
    /// item keeps the line as written. hledger refuses the prefix in front
    /// of a `P` line, of a `comment` block and of anything that is no
    /// directive, and so does `requireKnownDirective(_:lineNumber:)`.
    static func directive(_ line: String) -> String {
        guard let first = line.first, first == "!" || first == "@" else { return line }
        return String(line.dropFirst())
    }

    /// Refuses a line at the margin that opens with no word hledger reads, at
    /// its line, as hledger refuses it (issue #104).
    ///
    /// Only a line the earlier branches of `parse` left alone gets here: not
    /// blank, not a comment, not a block, not an `account` line and not a
    /// dated entry. Of those, hledger reads a periodic (`~`) or automated
    /// (`=`) entry, a directive opening with one of the words above, a `D`,
    /// `Y`, `P`, `N` or `C` line, and a line opening `--`, which it passes
    /// over as a comment, each but `P` with a `!` or `@` in front of it or
    /// without (`directive(_:)`). Anything else is
    /// a typo it stops at, and kept, the typo changed what the file says
    /// without a word: `decimal-markx ,` declared no comma, and every `€1.000`
    /// below it was a euro rather than a thousand. `declare(at:in:into:year:)`
    /// asks for every line at the margin, after `declare(from:into:year:)`
    /// has read it, so a `D` or `year` line that cannot be read is refused as
    /// that directive rather than as an unknown word; an indented line is a
    /// subdirective of the block above it, or refused there, and is not
    /// asked.
    func requireKnownDirective(_ line: String, lineNumber: Int) throws {
        guard let first = line.first else { return }
        if first == "~" { return try Self.requirePeriodicHeader(line, lineNumber: lineNumber) }
        if first == "=" { return }
        let body = Self.directive(line)[...]
        let isPrefixed = body.count < line.count
        if body.hasPrefix("--") { return }
        if let opener = body.first, Self.letterDirectives.contains(opener) && !(isPrefixed && opener == "P")
            || body.hasPrefix("year") { return }
        let word = body.prefix { $0 != " " && $0 != "\t" }
        guard Self.keywords.contains(String(word)) else {
            throw LedgerError.parseError(
                line: lineNumber,
                message: "Expected a dated entry, a directive or a comment, got '\(Self.entryHeader(line))'",
            )
        }
        let words = body.split(whereSeparator: \.isWhitespace)
        try requireBlockKind(of: line, words: words, lineNumber: lineNumber)
        // hledger wants something after these: a space, never a tab, after
        // `A` and `bucket`, and a word, a comment at least, after `account`.
        let isBare = ["A", "bucket"].contains(word) && body.dropFirst(word.count).first != " "
        if words.first == "account" ? words.count < 2 : isBare {
            throw LedgerError.parseError(line: lineNumber, message: "'\(words[0])' needs an argument after it")
        }
        // A `payee` or `tag` line names what it declares, and a payee name
        // opening with `;` is a comment, as hledger reads both.
        let isNaming = words.first == "payee" || words.first == "tag"
        if isNaming, words.count < 2 || words[0] == "payee" && words[1].hasPrefix(";") {
            throw LedgerError.parseError(line: lineNumber, message: "'\(words[0])' needs a name after it")
        }
        // A tag name is one word, where a payee's runs to the comment, so
        // hledger 2.0 refuses anything but a comment after it.
        if words.first == "tag" {
            let rest = body.dropFirst(3).drop(while: \.isWhitespace).drop { !$0.isWhitespace && $0 != ";" }
            if let next = rest.first(where: { !$0.isWhitespace }), next != ";" {
                throw LedgerError.parseError(line: lineNumber, message: "unexpected '\(next)' after the tag name")
            }
        }
    }

    /// Refuses an `apply` or `end` line that names no kind of block hledger
    /// 2.0 reads, as it refuses one: a bare `end` or `end apply`, `end foo`,
    /// `apply foo`, and a stray `end comment` outside a block.
    ///
    /// hledger 1 passed over a bare `end`, so nothing said which block it
    /// meant to close. 2.0 reads `apply account`, `apply year`, `apply tag`
    /// and `apply fixed`, closed by `end apply` and the kind, and `end
    /// aliases` and `end tag`. It reads every keyword after `end` with any
    /// word run on after it, so `end apply yearx` closes a year block, but
    /// for `end tag`, which takes nothing after it, and after `apply` it
    /// reads `account` alone. Whether a block of the kind is open, and what
    /// an `apply account` or `apply year` line names, is for
    /// `declare(from:into:year:)` to say.
    private func requireBlockKind(of line: String, words: [Substring], lineNumber: Int) throws {
        let kinds = ["year", "tag", "fixed"]
        let isRead = switch words.first {
        case "apply": words.count > 1 && (words[1] == "account" || kinds.contains(where: words[1].hasPrefix))
        case "end" where words.dropFirst().first == "apply":
            words.count > 2 && (["account"] + kinds).contains(where: words[2].hasPrefix)
        case "end": words.count > 1 && (words[1].hasPrefix("aliases") || words[1...] == ["tag"])
        default: true
        }
        guard isRead else {
            throw LedgerError.parseError(
                line: lineNumber,
                message: "hledger needs the kind of block here, as in apply account, end apply year or end aliases, "
                    + "got '\(Self.entryHeader(line))'",
            )
        }
    }

    /// Refuses an `apply account` line that ends the file with no newline
    /// after it, as hledger refuses it.
    static func requireNewline(after lines: [String], endsInNewline: Bool) throws {
        guard !endsInNewline, let last = lines.last else { return }
        let words = directive(last).split(whereSeparator: \.isWhitespace)
        guard words.prefix(2).elementsEqual(["apply", "account"]) else { return }
        throw LedgerError.parseError(line: lines.count, message: "an apply account line needs a newline after it")
    }
}
