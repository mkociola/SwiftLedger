// MARK: - Account aliases an `account` line declares

import Foundation

extension JournalParser {
    /// The `account` directive the line at `index` declares, once its type
    /// and the aliases under it are read, or `nil` when it declares none. A
    /// name an alias rewrites to nothing declares nothing, and its type is
    /// still read, as hledger reads it. The directive keeps the line as
    /// written, a `!` or `@` in front of the keyword included
    /// (`directive(_:)`).
    func readAccountLine(
        at index: Int, in lines: [String], style: inout JournalStyleCollector,
    ) throws -> AccountDirective? {
        let written = lines[index]
        let line = Self.directive(written)
        return try located(line: index + 1, entry: nil) {
            if var directive = try parseAccountDirective(line, in: style) {
                directive.sourceText = written
                try requireAccountType(at: index, in: lines)
                try declareAccountAliases(of: line, below: lines[(index + 1)...], into: &style.accountNames)
                return directive
            }
            guard line.hasPrefix("account"), [" ", "\t"].contains(line.dropFirst(7).first) else { return nil }
            if !splitInlineComment(line).0.dropFirst(7).allSatisfy(\.isWhitespace) {
                try requireAccountType(at: index, in: lines)
            }
            return nil
        }
    }

    /// Reads the account aliases the `account` line `line` declares into
    /// `names`, `below` being the lines under it: each `alias:` tag in its
    /// comment and in the indented comment lines straight under it, and each
    /// indented `alias` line in its block, as hledger 2.0 reads them.
    ///
    /// hledger 2.0 reads such an alias as a basic `alias` line written just
    /// after the `account` line, from the alias to the name the line writes,
    /// so `account Assets:Checking  ; alias: checking` books a `checking`
    /// posting below it, and `checking:Pending`, under `Assets:Checking`, and
    /// an `end aliases` line forgets it. The name written is the one aliased
    /// to, so that the `apply account` blocks open here go in front of it
    /// once, as they go in front of every name. A subdirective, or a line of
    /// nothing but spaces, ends the comment lines tags are read from, as it
    /// ends them for a `type:` tag (`AccountDeclarations`).
    ///
    /// - Throws: `LedgerError.unreadableDirective` for an `alias:` tag with
    ///   no name, which hledger 2.0 refuses.
    func declareAccountAliases(
        of line: String, below: some Sequence<String>, into names: inout AccountNameRewrites,
    ) throws {
        let (mainPart, comment) = splitInlineComment(line.replacingOccurrences(of: "\r", with: " "))
        let written = String(mainPart.dropFirst("account ".count)).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\t", with: " ")
        var tagLines = [comment ?? ""]
        var aliases: [String] = []
        var readingTags = true
        for text in below.prefix(while: \.isIndentedLine) {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if readingTags, text.isIndentedTagLine {
                tagLines.append(String(text.commentText))
                continue
            }
            readingTags = false
            let words = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if words.first == "alias", let alias = words.dropFirst().first {
                aliases.append(alias.trimmingCharacters(in: .whitespaces))
            }
        }
        // hledger 2.0 reads the tag's name in any case, `Alias:` included,
        // where the `alias` subdirective has to be written in lower case.
        let tagged = tagLines.flatMap(Tag.all(in:)).filter { $0.name.lowercased() == "alias" }.map(\.value)
        if tagged.contains(where: \.isEmpty) {
            throw LedgerError.unreadableDirective(line, reason: "an alias: tag names the account's other name")
        }
        names.aliases += (tagged + aliases).map { .name(old: $0, new: written) }
    }

    /// Reads an `account NAME` line, with its inline comment split off so the
    /// comment text never becomes part of the declared account name.
    ///
    /// Returns `nil` when the line is not an `account` directive, names no
    /// account at all, or is indented: hledger reads an indented `account`
    /// line as a subdirective under an `account` or `commodity` block and
    /// refuses it outside every block, where the parser used to declare the
    /// account wherever the line stood (issue #118).
    ///
    /// The line arrives without its line ending, as every line does. Left on
    /// in a CRLF file, the `\r` would land in the name, or in the comment when
    /// there is one, and `Ledger.accounts` would list the declared account
    /// twice, the second time with nothing posted to it. A `\r` anywhere else
    /// on the line is not a line ending, and hledger reads it as a space, so
    /// the parser does too, and the same for a tab inside the name. The line itself is kept as it came
    /// (`AccountDirective.sourceText`), so the `\r` goes back into the file.
    ///
    /// The account is declared under the name the `alias` and `apply
    /// account` lines in force give it, as hledger declares it, and the name
    /// the line wrote is kept for the serializer (`AccountNameRewrites`). An
    /// alias that rewrites the name to nothing leaves nothing to declare, and
    /// hledger 2.0 declares nothing, so the line is kept as one the parser
    /// does not model.
    func parseAccountDirective(_ line: String, in style: JournalStyleCollector) throws -> AccountDirective? {
        // hledger 2.0 reads the keyword in lower case alone, as every other
        // one, and a tab after it as it reads a space.
        guard line.hasPrefix("account"), [" ", "\t"].contains(line.dropFirst(7).first) else { return nil }
        let (mainPart, comment) = splitInlineComment(line.replacingOccurrences(of: "\r", with: " "))
        let name = String(mainPart.dropFirst("account ".count)).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\t", with: " ")
        guard !name.isEmpty else { return nil }
        // A bracket or a parenthesis opening the name marks a posting's
        // kind, which hledger 2.0 refuses on an `account` line.
        if let first = name.first, "([".contains(first) {
            throw LedgerError.unreadableDirective(line, reason: "it takes an account name without brackets")
        }
        try style.accountNames.requireGroups(booking: name)
        let booked = style.accountNames.booked(name)
        guard !booked.isEmpty else { return nil }
        var directive = try AccountDirective(
            name: booked,
            comment: comment?.trimmingCharacters(in: .whitespaces),
            writtenName: booked == name ? nil : name,
        )
        directive.sourceText = line
        return directive
    }
}
