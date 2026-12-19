// MARK: - Parsing utilities

import Foundation

extension JournalParser {
    /// The markers that make a line outside a transaction a full-line comment,
    /// at the margin or indented.
    ///
    /// These three are the ones hledger 2.0 reads. ledger also takes `%` and
    /// `|`, and hledger refuses a file holding either, so the parser refuses
    /// it too (`requireKnownDirective`) rather than load a file hledger will
    /// not open. `JournalSerializer` writes a comment back untouched when it
    /// starts with one of these, so the two lists have to say the same thing:
    /// widening one without the other would turn a parsed `# note` into
    /// `; # note` on the way out, or write a `% note` the next parse refuses.
    static let fullLineCommentMarkers: Set<Character> = [";", "#", "*"]

    /// Whether a line outside a transaction is a full-line comment.
    ///
    /// Takes the line already trimmed: an indented `  ; note` between entries
    /// is a comment too, and keeps its indentation in the item.
    func isFullLineComment(_ trimmed: String) -> Bool {
        guard let first = trimmed.first else { return false }
        return Self.fullLineCommentMarkers.contains(first)
    }

    /// Whether `line` opens a block comment: `comment` at column 0, with
    /// nothing after it but spaces or tabs.
    ///
    /// hledger 2.0 takes only the bare keyword: it refuses `comment draft`
    /// and `comment ; note`, and refuses ledger's `test` blocks outright, so
    /// those lines open no block here either and are refused as directives
    /// hledger does not read. Refusing them still keeps a ledger user's
    /// parked entries from being booked, which is what issue #17 is about.
    ///
    /// The keyword is case-sensitive and must start the line: `Comment`,
    /// `comments` and an indented `  comment` are all something else. The
    /// line is one `parse` has taken the line ending off: with the `\r` of a
    /// Windows ending still on it, `comment\r` would open no block and the
    /// entries parked under it would be booked, which is issue #48.
    func isCommentBlockStart(_ line: String) -> Bool {
        isBareKeyword(line, "comment")
    }

    /// Whether `line` closes a block comment: `end comment` at column 0,
    /// read the same way as the opening keyword. An indented `  end comment`
    /// is block content rather than its end, and so is `end test`, which
    /// hledger 2.0 does not take as closing anything.
    func isCommentBlockEnd(_ line: String) -> Bool {
        isBareKeyword(line, "end comment")
    }

    private func isBareKeyword(_ line: String, _ keyword: String) -> Bool {
        line.hasPrefix(keyword) && line.dropFirst(keyword.count).allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// Reads the block comment opening at `start` and returns one item per
    /// line it spans, the opening and closing keyword lines included.
    ///
    /// The block runs to the first `end comment` at column 0, or to the end
    /// of the file when nothing closes it, as in hledger. Its lines are kept verbatim as directives so the file goes
    /// back byte for byte, a whitespace-only line among them included; only
    /// an empty line becomes `.blank`, exactly as it would at the top level.
    ///
    /// hledger wants a newline after every line of a block, the closing
    /// keyword included, and refuses a file whose last line belongs to one and
    /// has none, so this refuses it too, at that line (issue #66). Whether the
    /// file ends in a newline is asked of the text rather than of `lines`: a
    /// stray `\r` at the very end is an empty last line there, and still no
    /// newline to hledger.
    func parseCommentBlock(lines: [String], from start: Int, fileEndsInNewline: Bool) throws -> [JournalItem] {
        var items: [JournalItem] = [.directive(lines[start])]
        var index = start + 1
        while index < lines.count {
            let line = lines[index]
            // hledger reads a line opening `end comment` as the end of the
            // block, and refuses it when anything but spaces follows.
            if line.hasPrefix("end comment"), !isCommentBlockEnd(line) {
                throw LedgerError.parseError(
                    line: index + 1, message: "Expected nothing after end comment, got '\(Self.entryHeader(line))'",
                )
            }
            items.append(line.isEmpty ? .blank : .directive(line))
            index += 1
            if isCommentBlockEnd(line) { break }
        }
        if start + items.count == lines.count, !fileEndsInNewline {
            throw LedgerError.parseError(
                line: lines.count,
                message: "The file ends on a line of a block comment with no newline after it",
            )
        }
        return items
    }

    /// Whether an indented line inside a transaction is a full-line comment
    /// rather than a posting.
    ///
    /// Only `;` marks a comment here, as hledger reads it: a leading `*` or
    /// `!` is a posting's status, and a line opening with `#`, `%` or `|` is
    /// a posting on an account of that name, where at the top level `#` and
    /// `*` start a comment too (see `fullLineCommentMarkers`).
    func isTransactionComment(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(";")
    }

    /// Splits the inline comment off an `account` directive: two or more
    /// spaces, then `;`.
    ///
    /// A transaction header opens its comment at the first `;` past the code,
    /// as hledger reads it, and `parseHeader` splits it there itself. A
    /// posting line goes through `splitPostingComment` instead, which takes
    /// a `;` after one space as well. The two-space rule is there to end an
    /// account name, and past the name a posting line is an amount field,
    /// where ledger and hledger open a comment at the first `;` however few
    /// spaces come before it.
    func splitInlineComment(_ str: String) -> (String, String?) {
        // Inline comment: 2+ spaces followed by ;
        var prevWasSpace = false
        var prevPrevWasSpace = false
        for idx in str.indices {
            let char = str[idx]
            if char == ";", prevWasSpace, prevPrevWasSpace {
                // Find actual start (back up to first of the 2+ spaces)
                var commentStart = idx
                var searchIdx = str.index(before: idx)
                while searchIdx >= str.startIndex, str[searchIdx] == " " || str[searchIdx] == "\t" {
                    commentStart = searchIdx
                    if searchIdx == str.startIndex { break }
                    searchIdx = str.index(before: searchIdx)
                }
                let main = String(str[..<commentStart]).trimmingCharacters(in: .init(charactersIn: " \t"))
                let comment = String(str[str.index(after: idx)...])
                return (main, comment)
            }
            prevPrevWasSpace = prevWasSpace
            prevWasSpace = (char == " " || char == "\t")
        }
        return (str, nil)
    }

    func splitAccountAndAmount(_ str: String) -> (String, String?) {
        // Account name ends at 2+ consecutive spaces
        var consecutiveSpaces = 0
        var splitIdx: String.Index?

        for idx in str.indices {
            let char = str[idx]
            if char == " " || char == "\t" {
                consecutiveSpaces += 1
                if consecutiveSpaces >= 2, splitIdx == nil {
                    splitIdx = idx
                }
            } else {
                consecutiveSpaces = 0
            }
        }

        guard let split = splitIdx else {
            return (str.trimmingCharacters(in: .whitespaces), nil)
        }

        // Find the start of the 2+-space run
        var runStart = split
        var check = str.index(before: split)
        while check >= str.startIndex, str[check] == " " || str[check] == "\t" {
            runStart = check
            if check == str.startIndex { break }
            check = str.index(before: check)
        }

        let account = String(str[..<runStart]).trimmingCharacters(in: .whitespaces)
        let amount = String(str[str.index(after: split)...]).trimmingCharacters(in: .whitespaces)
        return (account, amount.isEmpty ? nil : amount)
    }

    /// Splits text at the first `;` into what comes before it and the comment
    /// the `;` opens.
    ///
    /// A posting's amount field is cut this way: `    expenses    $66.00 ; an
    /// expense` is an amount and a comment in ledger and in hledger, and one
    /// space before the `;` is enough, because the two spaces belong to the
    /// rule that ends the account name and that rule has already done its work
    /// by the time this is called. Reading the line the other way is what
    /// issue #18 reported from a real journal, where the amount came through
    /// as 66, the comment was dropped without a word, and any edit to the
    /// entry wrote the line back without it.
    ///
    /// The sample amount of a `D`, `commodity` or `format` directive is cut
    /// the same way: `D $1,000.00 ; house style` states a style and says why,
    /// and the amount parser must be handed the style alone.
    ///
    /// Everything from the first `;` is the comment, so a `;` inside one stays
    /// inside it, but for one in a lot's label, `{2026-01-15, "a;b", $50}`,
    /// which hledger 2.0 keeps in the label (`scanAmountField(_:)`). The
    /// text comes back `nil` when there is nothing but the
    /// comment, which is the `Assets:Checking  ; note` line that writes no
    /// amount at all, and is trimmed either way.
    func splitPostingComment(_ field: String?) -> (String?, String?) {
        guard let field else { return (nil, nil) }
        guard let marker = Self.scanAmountField(field).comment else {
            let text = field.trimmingCharacters(in: .whitespaces)
            return (text.isEmpty ? nil : text, nil)
        }
        let text = String(field[..<marker]).trimmingCharacters(in: .whitespaces)
        return (text.isEmpty ? nil : text, String(field[field.index(after: marker)...]))
    }
}

extension String {
    /// This string with a space for each `character`, an ASCII one: the
    /// string itself when it holds none, as nearly every line read does,
    /// without the search and the copy a replacement makes.
    func spacing(_ character: Character) -> String {
        guard let byte = character.asciiValue, utf8.contains(byte) else { return self }
        return replacingOccurrences(of: String(character), with: " ")
    }
}
