// MARK: - Comment lines that belong to the entry below them

import Foundation

extension Journal {
    /// Decodes a journal through `init`, so that each entry's
    /// `Transaction.precedingComments` is read off the items, as it is for a
    /// parsed journal, and an entry removed from a decoded journal can be put
    /// back with its comments.
    ///
    /// Each entry balances by what the journal's file tree declares about
    /// lots, as it did when it was parsed: a gain posting a `commodity` line
    /// tagged `lots:` leaves out of the balance would otherwise unbalance
    /// it. So the items are read once with the balance unchecked, to learn
    /// the declarations, and again by them (`Transaction.DecodingBalance`).
    /// An included file's journal reads its items as the including one does.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: DecodingKeys.self)
        let items = { try container.decode([JournalItem].self, forKey: .items) }
        guard case .alone = Transaction.decoding else {
            try self.init(items: items())
            return
        }
        let unchecked = try Transaction.$decoding.withValue(.unchecked) { try Journal(items: items()) }
        let lots = LotContext(journal: unchecked)
        try self.init(items: Transaction.$decoding.withValue(.declared(lots)) { try items() })
    }

    private enum DecodingKeys: String, CodingKey {
        case items
    }

    /// The `.comment` items directly above the item at `index` that hledger
    /// 2.0 counts as part of the entry there.
    ///
    /// hledger prints them with the entry, so they are the entry's: a run of
    /// full-line comments with nothing between it and the header, a blank
    /// line, a line of nothing but spaces, a directive or a block comment
    /// ending the run. Indented comments at the top of the run are the
    /// exception, when a block that takes indented lines stands right above
    /// them, an `account` or `commodity` declaration say: there they are the
    /// block's, as hledger reads them.
    func attachedCommentRange(above index: Int) -> Range<Int> {
        var start = index
        while start > items.startIndex, case .comment = items[start - 1] {
            start -= 1
        }
        guard blockAbove(start) else { return start ..< index }
        while start < index, case let .comment(text) = items[start], text.isIndentedLine {
            start += 1
        }
        return start ..< index
    }

    /// Sets `Transaction.precedingComments` on the entry that the comment
    /// lines from `index` down lead to, if one does, from the items as they
    /// stand. `remove` and `replace` call this where they changed something,
    /// so the copy each entry carries is the one a removal takes away with
    /// it. `append` does not, and an entry it puts under comment lines the
    /// journal held carries only its own.
    mutating func attachComments(from index: Int) {
        var entry = index
        while entry < items.endIndex, case .comment = items[entry] {
            entry += 1
        }
        guard entry < items.endIndex, case let .transaction(stored) = items[entry] else { return }
        // With no comment line directly above it, the range is empty, so an
        // entry carrying none already is left as it is. Writing it back the
        // same would copy it out and in, and for a journal `init` just took
        // its items from, copy all of `items` the first time.
        let commentAbove = if entry > items.startIndex, case .comment = items[entry - 1] { true } else { false }
        guard commentAbove || !stored.precedingComments.isEmpty else { return }
        var transaction = stored
        transaction.precedingComments = items[attachedCommentRange(above: entry)].compactMap {
            if case let .comment(text) = $0 { text } else { nil }
        }
        items[entry] = .transaction(transaction)
    }

    /// `attachComments(from:)` for every entry of this file.
    mutating func attachComments() {
        for index in items.indices {
            if case .transaction = items[index] { attachComments(from: index) }
        }
    }

    /// Whether the line above `index` is in a block that takes indented
    /// lines: an `account`, `commodity`, `payee` or `tag` declaration, an
    /// `assert` rule, or a periodic or automated entry, with any indented
    /// lines it already has.
    private func blockAbove(_ index: Int) -> Bool {
        for item in items[..<index].reversed() {
            switch item {
            case .accountDirective:
                return true
            case let .directive(text), let .comment(text):
                guard text.isIndentedLine else { return Self.opensBlock(text) }
            default:
                return false
            }
        }
        return false
    }

    private static func opensBlock(_ written: String) -> Bool {
        let line = JournalParser.directive(written)
        if line.hasPrefix("~") || line.hasPrefix("=") || AssertRule.isRule(line) { return true }
        let word = line.prefix { $0 != " " && $0 != "\t" }
        return ["account", "commodity", "payee", "tag"].contains(String(word))
    }

    /// The items `append(_:)` inserts at `index` for `item`: an entry's
    /// comment lines in front of it, then the entry carrying them, or an
    /// `account` directive with the lines indented under it after it. The
    /// indented lines a posting or a block above `index` would take are
    /// written flush left, so they stay the entry's.
    func withAttachedComments(_ item: JournalItem, at index: Int) -> [JournalItem] {
        if case var .accountDirective(directive) = item {
            let below = directive.subdirectives
            directive.subdirectives = []
            return [.accountDirective(directive)] + below
        }
        guard case var .transaction(transaction) = item else { return [item] }
        let entryAbove = if index > items.startIndex, case .transaction = items[index - 1] { true } else { false }
        if entryAbove || blockAbove(index) {
            var leading = true
            transaction.precedingComments = transaction.precedingComments.map { text in
                leading = leading && text.isIndentedLine
                return leading ? String(text.drop { $0 == " " || $0 == "\t" }) : text
            }
        }
        return transaction.precedingComments.map(JournalItem.comment) + [.transaction(transaction)]
    }
}

extension String {
    /// Whether the line opens with a space or a tab.
    var isIndentedLine: Bool {
        unicodeScalars.first == " " || unicodeScalars.first == "\t"
    }

    /// Whether this is an indented `;` comment line, the only kind under a
    /// directive hledger 2.0 reads tags from. A `#` or `*` line there is a
    /// comment too, but it ends the tag lines as a subdirective does.
    var isIndentedTagLine: Bool {
        isIndentedLine && trimmingCharacters(in: .whitespaces).first == ";"
    }

    /// The text of a whole comment line, kept verbatim, as `Tag.all(in:)`
    /// reads it: without its indentation and the `;` marker opening it. A
    /// line's inline comment has had its marker taken off by the parser
    /// already, so this is for the lines alone.
    var commentText: Substring {
        let text = drop { $0 == " " || $0 == "\t" }
        return text.first == ";" ? text.dropFirst() : text
    }
}
