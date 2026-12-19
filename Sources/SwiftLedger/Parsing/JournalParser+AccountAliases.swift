// MARK: - Account aliases an `account` line declares

import Foundation

extension JournalParser {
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
                tagLines.append(text)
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

    /// The `account` line at `index` as a directive, with the aliases it
    /// declares read into `style`, or `nil` for a line that is none. The
    /// directive keeps the line as written, a `!` or `@` in front of the
    /// keyword included (`directive(_:)`).
    func accountDirective(
        at index: Int, in lines: [String], style: inout JournalStyleCollector,
    ) throws -> AccountDirective? {
        let line = lines[index]
        return try located(line: index + 1, entry: nil) {
            // A bracket or a parenthesis opening the name marks a posting's
            // kind, which hledger 2.0 refuses on an `account` line.
            if let first = accountName(in: Self.directive(line))?.name.first, "([".contains(first) {
                throw LedgerError.unreadableDirective(line, reason: "it takes an account name without brackets")
            }
            guard var directive = try parseAccountDirective(Self.directive(line), in: style) else {
                // A name an alias rewrites to nothing declares nothing, and
                // its type is still read, as hledger reads it.
                if accountName(in: Self.directive(line)) != nil { try requireAccountType(at: index, in: lines) }
                return nil
            }
            directive.sourceText = line
            try requireAccountType(at: index, in: lines)
            try declareAccountAliases(of: Self.directive(line), below: lines[(index + 1)...], into: &style.accountNames)
            return directive
        }
    }

    /// The account name an `account` line writes, and its comment, or `nil`
    /// for a line that is no `account` line or names nothing.
    func accountName(in line: String) -> (name: String, comment: String?)? {
        // hledger 2.0 reads a tab after the keyword as it reads a space, and
        // the keyword in lower case alone, as every other one.
        guard line.hasPrefix("account"), [" ", "\t"].contains(line.dropFirst(7).first) else { return nil }
        let (mainPart, comment) = splitInlineComment(line.replacingOccurrences(of: "\r", with: " "))
        let name = String(mainPart.dropFirst("account ".count)).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\t", with: " ")
        return name.isEmpty ? nil : (name, comment)
    }
}
