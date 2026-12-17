import Foundation

/// An `account` directive that appears in a journal file.
///
/// Declaring an account explicitly is optional in plain-text accounting;
/// accounts are also inferred from postings. Directives allow an explicit
/// account type to be specified.
///
/// A directive is written on one line, `account NAME  ; COMMENT`, so neither
/// value may hold a line break: the rest of it would land on a line of its
/// own, where the next parse reads a dated line as an entry nobody wrote and
/// anything else as a directive. `init` refuses one with
/// `LedgerError.lineBreakInField`, naming `"name"` or `"comment"`, by the
/// same test `Transaction.init` applies to its own fields. A value the next
/// parse would read back as other syntax, such as a name holding the two
/// spaces and `;` that open the comment, is refused too, with
/// `LedgerError.syntaxInField`, for the reasons
/// `Transaction.validateAccountDirectiveSyntax` gives.
public struct AccountDirective: Sendable, Codable, Hashable {
    public let name: String
    public let type: AccountType?
    /// Inline comment text following the account name (the part after `; `).
    public let comment: String?
    /// The name the line wrote, when an `apply account` or `alias` line above
    /// it declares the account under another, or `nil`. Set by the parser
    /// and written back by the serializer, as `Posting.writtenAccountName`
    /// is; a decoded one is held to the rules `name` is held to, since it is
    /// the name the line is written with.
    public internal(set) var writtenName: String?
    /// The line this directive was read from, verbatim, or `nil` for one
    /// built in code. Written back in place of the line the fields make, for
    /// the reasons `Transaction.sourceText` is, and no part of the value.
    public internal(set) var sourceText: String?

    /// - Throws: `LedgerError.lineBreakInField` if `name` or `comment` holds
    ///   `\n` or `\r`; `LedgerError.syntaxInField` if `name` is empty, has
    ///   whitespace at either end or holds two spaces or tabs in a row, or if
    ///   `comment` has whitespace at either end;
    ///   `LedgerError.invalidAccountName` if `name` has an empty part, `a::b`,
    ///   `:a` or `a:`, which hledger 2.0 refuses on an `account` line.
    public init(name: String, type: AccountType? = nil, comment: String? = nil) throws {
        try self.init(name: name, type: type, comment: comment, writtenName: nil)
    }

    /// The parser's way in, and the decoder's: the same checks, with the name
    /// the line wrote, which is the one hledger checks for an empty part.
    init(name: String, type: AccountType? = nil, comment: String?, writtenName: String?) throws {
        try Transaction.requireOneLine(name, at: "name")
        try Transaction.requireOneLine(comment, at: "comment")
        try Transaction.validateAccountDirectiveSyntax(name: name, comment: comment)
        try Transaction.requireOneLine(writtenName, at: "writtenName")
        if let writtenName { try Transaction.validateAccountName(writtenName, at: "writtenName") }
        try Transaction.requireWholeParts(writtenName ?? name)
        self.name = name
        self.type = type
        self.comment = comment
        self.writtenName = writtenName
    }

    /// Decodes a directive through `init`, so that a document SwiftLedger did
    /// not write is held to the same rule and refused with the same error.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: container.decode(String.self, forKey: .name),
            type: container.decodeIfPresent(AccountType.self, forKey: .type),
            comment: container.decodeIfPresent(String.self, forKey: .comment),
            writtenName: container.decodeIfPresent(String.self, forKey: .writtenName),
        )
    }
}

/// A top-level item stored in an ordered journal AST.
///
/// Preserving all item types (including blank lines and comments) ensures
/// that serialisation round-trips do not alter the file's layout.
public enum JournalItem: Sendable, Codable, Hashable {
    case transaction(Transaction)
    case accountDirective(AccountDirective)
    case comment(String)
    /// A line SwiftLedger does not model: an unsupported directive such as
    /// `P`, `commodity`, `alias`, `D` or `year`, an `include` line read from
    /// text rather than from a file, an indented
    /// sub-directive, or any other content outside the supported grammar.
    ///
    /// Every line of a block comment lands here too, the `comment` or `test`
    /// line that opens it and the `end comment` or `end test` line that closes
    /// it included (an empty line inside one is `.blank`).
    /// The block's contents are text the file tells the reader to skip, so a
    /// transaction written there arrives as directive lines rather than as a
    /// `.transaction`.
    ///
    /// The payload is the source line **verbatim**, including its original
    /// indentation, and is written back byte-for-byte. Content SwiftLedger
    /// cannot interpret is never reinterpreted, commented out, or dropped.
    /// The line ending is no part of the line: it is kept once for the whole
    /// file, in `Journal.lineEnding`. A value holding `\n` is written as the
    /// lines it holds, and the next parse reads each on its own, so a dated
    /// one comes back as an entry: `LedgerManager` refuses one.
    ///
    /// A line holding nothing but spaces or tabs lands here as well, in a
    /// block or out of one. The parser reads it as a blank line, and it is
    /// kept here because `.blank` could not write its whitespace back.
    case directive(String)
    /// An empty line. One holding spaces or tabs is a `.directive`, which
    /// keeps them.
    case blank
    /// An `include` line read from a file, with the journal of every file it
    /// names (`IncludedFiles`). Only `JournalParser.parse(fileAt:)` makes
    /// one; text has no directory to find a file from, so `parse(_:)` keeps
    /// the line as a `.directive`.
    case include(IncludedFiles)
}

/// An ordered sequence of journal items forming a complete ledger file.
///
/// The `Journal` is an immutable value type representing the parse result of
/// one `.ledger` / `.journal` file. Use `Ledger` to perform queries over a
/// `Journal`. A file that includes others holds their journals in its
/// `.include` items, each one file with its own layout, so the journal is a
/// tree of files. Equality is synthesised over every stored property, the
/// file a journal came from included.
public struct Journal: Sendable, Codable, Hashable {
    public internal(set) var items: [JournalItem]

    /// The file this journal was read from, or `nil` for one parsed from text,
    /// built in code or decoded from JSON.
    ///
    /// An edit to an entry of an included file has to be written back to that
    /// file, and this is how the store knows which one. Not encoded: it names
    /// a place on one machine, not anything the journal records.
    public internal(set) var file: URL?

    /// Whether `append`, `remove`, `replace` or `removeAccountDirective`
    /// changed this file's own items since it was read. The store writes an
    /// included file only when this is set: comparing texts cannot tell an
    /// edit made here from one made in another app, or from a file the
    /// serializer writes back with one line ending where it read two. Not
    /// encoded, and no part of equality (`EditMark`).
    var edited = EditMark()

    /// How this file writes each commodity it mentions — decimal places,
    /// thousands separators and where a minus sign goes — as `JournalParser`
    /// found it.
    ///
    /// `JournalSerializer` writes a transaction it has to format in the style
    /// recorded here, so that editing one entry in a file of `$1,234.50` does
    /// not restyle that entry's amounts to `$1240.5` and put a change nobody
    /// asked for in the diff. A transaction nobody edited never reaches that
    /// code at all: it is replayed from its own source lines.
    ///
    /// Empty for a journal built in code, and for one decoded from JSON —
    /// this describes one file's layout rather than the events it records, so
    /// it is not encoded, exactly as `Transaction.sourceText` is not. A
    /// commodity that is missing here is written in
    /// `CommodityFormat.default(for:)`.
    ///
    /// The decimal mark here is the file's one answer for the commodity. A
    /// file may switch marks part way through, so a rebuilt entry is written
    /// with the mark a `decimal-mark`, `commodity` or `D` line in force where
    /// it stands declares, when one does, and with this one otherwise.
    public private(set) var commodityFormats: [String: CommodityFormat] = [:]

    /// How this file lines its posting amounts up, or `nil` when it showed no
    /// amount to learn from.
    ///
    /// Recorded for the same reason as `commodityFormats` and used the same
    /// way: a transaction the serializer has to format is laid out at the
    /// file's own margin rather than at the library's default of column 52, so
    /// an edit does not drag one entry's columns away from every other entry's.
    /// Not encoded, for the same reason again — it describes one file's layout.
    public private(set) var amountAlignment: AmountAlignment?

    /// The whitespace this file indents its postings with — two spaces, four,
    /// a tab — or `nil` when it showed none.
    ///
    /// Recorded and applied for the same reason as `amountColumn`: re-indenting
    /// the one entry the user edited is a change nobody asked for. Not encoded.
    public private(set) var postingIndent: String?

    /// How this file ends its lines, or `.unix` for a journal that came from
    /// no file.
    ///
    /// Recorded and applied for the same reason as `postingIndent`, to every
    /// line rather than to a rebuilt entry alone: the parser takes the ending
    /// off each line it reads, so nothing in `items` holds one, and
    /// `JournalSerializer` puts this one back between them. A file that mixes
    /// the two endings is read as the one most of its lines use, and is
    /// written back in that one throughout. Not encoded.
    public private(set) var lineEnding: LineEnding = .unix

    public init(
        items: [JournalItem] = [],
        commodityFormats: [String: CommodityFormat] = [:],
        amountAlignment: AmountAlignment? = nil,
        postingIndent: String? = nil,
        lineEnding: LineEnding = .unix,
        file: URL? = nil,
    ) {
        self.items = items
        self.file = file
        self.commodityFormats = commodityFormats
        self.amountAlignment = amountAlignment
        self.postingIndent = postingIndent
        self.lineEnding = lineEnding
    }

    /// The encoded shape of a journal. `commodityFormats`, `amountAlignment`,
    /// `postingIndent`, `lineEnding` and `file` are deliberately absent: they
    /// describe one file rather than the events it records.
    private enum CodingKeys: String, CodingKey {
        case items
    }

    /// Appends an item to the journal: at the end, unless the journal ends
    /// inside a block comment and the item is of a kind a block cannot hold.
    ///
    /// A `comment` or `test` block that nothing closes runs to the end of the
    /// file, so an entry written after its last line would be written into it.
    /// It would be counted until the next load and read as text from then on,
    /// with nothing thrown to say so. A transaction, an `account` directive or
    /// a comment goes in front of the line that opens the block instead, and
    /// the open block stays the last thing in the file.
    ///
    /// Only the item is inserted, with no blank line beside it, exactly as at
    /// the end of a journal. Removing it again therefore gives the file back
    /// byte for byte, which an undo step depends on.
    ///
    /// A `.directive` or a `.blank` goes at the end whatever the journal ends
    /// in. Those are the items a block is made of, so a journal copied or
    /// built one item at a time keeps its blocks where they were. The price is
    /// that such a line appended to a journal ending inside a block is part of
    /// the block from then on: a `D` or `P` line added there states nothing.
    public mutating func append(_ item: JournalItem) {
        switch item {
        case .transaction, .accountDirective, .comment, .include:
            items.insert(item, at: openBlockCommentIndex ?? items.endIndex)
        case .directive, .blank:
            items.append(item)
        }
        edited.isSet = true
    }

    /// The index of the line opening the block comment this journal ends
    /// inside, or `nil` when it ends outside one.
    ///
    /// Read forward, the way `JournalParser` reads the file and with its own
    /// keyword rule, because a block cannot be told from its last lines: an
    /// opening keyword inside a block is one more line of it, so the last
    /// such line in the journal is not always where its block began.
    ///
    /// The reading starts after the last item that is neither a directive nor
    /// a blank, rather than at the top. The parser reads no other kind inside
    /// a block and `append` puts none there, so in a journal those two made,
    /// whatever follows the last such item starts outside a block. Reading
    /// from the top instead costs a pass over every item on every append,
    /// which an importer adding entries in a loop pays once per entry.
    ///
    /// `remove` and `replace` can undo that, by taking a closing line out or
    /// putting an opening one in front of an entry, and so can a hand-built
    /// list of items. The entry left behind the opening line is then already
    /// text on the next load, and one appended afterwards follows it there.
    private var openBlockCommentIndex: Int? {
        trailingBlocks.opening
    }

    /// Whether the journal's last line is a line of a block comment, its
    /// closing keyword included, rather than a blank one.
    ///
    /// hledger refuses a file whose last line is one of these with no newline
    /// after it, and so does `JournalParser` (issue #66). A parsed journal
    /// that ended in a newline ends on a blank item instead, but removing the
    /// entry that followed a closed block leaves the closing line last, so
    /// `JournalSerializer` asks this and writes the newline the file needs.
    var endsOnBlockCommentLine: Bool {
        trailingBlocks.endsOnBlockLine
    }

    /// Walks the directives and blanks at the end of the journal the way
    /// `JournalParser` reads them, for `openBlockCommentIndex` and
    /// `endsOnBlockCommentLine`.
    private var trailingBlocks: (opening: Int?, endsOnBlockLine: Bool) {
        // ponytail: starts after the last non-block item, which trusts that
        // none sits inside an open block. Scan from index 0, or have the
        // parser record the open block, if `remove`/`replace` on a block's
        // keyword lines has to be survived.
        let lastOutside = items.lastIndex {
            switch $0 {
            case .transaction, .accountDirective, .comment, .include: true
            case .directive, .blank: false
            }
        }
        let parser = JournalParser()
        var opening: Int?
        var inBlock = false
        for index in (lastOutside.map { $0 + 1 } ?? items.startIndex) ..< items.endIndex {
            guard case let .directive(text) = items[index] else { continue }
            inBlock = opening != nil || parser.isCommentBlockStart(text)
            if opening == nil {
                if parser.isCommentBlockStart(text) { opening = index }
            } else if parser.isCommentBlockEnd(text) {
                opening = nil
            }
        }
        guard case .directive = items.last else { return (opening, false) }
        return (opening, inBlock)
    }

    /// Removes the first occurrence of `item` from the journal, and with an
    /// `account` directive the indented lines under it (`removeItem(at:)`).
    ///
    /// Equality is value-based: if the journal contains two structurally
    /// identical items, only the first one is removed. This file's own items
    /// are searched first, then each included file's in document order
    /// (`editIncluded(_:)`), and the item is removed from the file holding it.
    ///
    /// - Returns: `true` if a matching item was found and removed;
    ///   `false` if no match exists.
    @discardableResult
    public mutating func remove(_ item: JournalItem) -> Bool {
        guard let idx = items.firstIndex(of: item) else {
            return editIncluded { $0.remove(item) ? true : nil } ?? false
        }
        removeItem(at: idx)
        return true
    }

    /// Removes the item at `index`, and with an `account` directive the
    /// indented lines under it, which are its subdirectives: a `note`, a
    /// `type`, an indented comment or a line of nothing but spaces among
    /// them. They are `.directive` and `.comment` items of their own, as the
    /// parser keeps them, and left behind they stood under whatever came
    /// before the directive: under another directive, a line hledger refuses
    /// and so does the parser, and under an entry, a posting nobody wrote
    /// that the next parse booked (issue #117). A blank line ends the block,
    /// as it does for the parser, so the next declaration's lines stay. The
    /// directive handed back does not carry them; an undo restores the line
    /// alone.
    private mutating func removeItem(at index: Int) {
        edited.isSet = true
        guard case .accountDirective = items.remove(at: index) else { return }
        let indented = { (text: String) in text.unicodeScalars.first == " " || text.unicodeScalars.first == "\t" }
        while index < items.count, let text = items[index].verbatimLine, indented(text) {
            items.remove(at: index)
        }
    }

    /// Replaces the first occurrence of `item` with `replacement`, in place.
    ///
    /// The position is the point. Removing an item and appending its successor
    /// leaves the file reordered — the edited entry torn out of its date order
    /// and left at the end — which in a journal kept in version control is two
    /// changed hunks for a one-field edit, neither of them where the reader is
    /// looking. Equality is value-based, and the search order is the one
    /// `remove(_:)` uses, so an entry of an included file is replaced there.
    ///
    /// - Returns: `true` if a matching item was found and replaced;
    ///   `false` if no match exists, in which case nothing changed.
    @discardableResult
    public mutating func replace(_ item: JournalItem, with replacement: JournalItem) -> Bool {
        guard let idx = items.firstIndex(of: item) else {
            return editIncluded { $0.replace(item, with: replacement) ? true : nil } ?? false
        }
        items[idx] = replacement
        edited.isSet = true
        return true
    }

    /// Removes the `account` directive declaring `name`, with the indented
    /// lines under it (`removeItem(at:)`), and returns it.
    ///
    /// Keyed by name, so the caller neither has to know the directive's `type`
    /// and `comment` to remove it, nor loses them by removing it: handed back
    /// to `append(_:)`, the returned value reproduces the line verbatim, where
    /// an appended `account` directive lands (the end of the journal, or in front of a
    /// block comment left open there) and not at its old position.
    /// Removing by value through `remove(_:)` can do neither. The subdirectives
    /// are not carried: an undo restores the declaration without them.
    ///
    /// If two lines declare the same account, only the first is removed, in
    /// the search order `remove(_:)` uses.
    ///
    /// - Returns: The directive removed, or `nil` if nothing declared `name`.
    @discardableResult
    public mutating func removeAccountDirective(named name: String) -> AccountDirective? {
        for (index, item) in items.enumerated() {
            guard case let .accountDirective(directive) = item, directive.name == name else { continue }
            removeItem(at: index)
            return directive
        }
        return editIncluded { $0.removeAccountDirective(named: name) }
    }
}

private extension JournalItem {
    /// The text of a line kept as it came, a directive or a full-line
    /// comment, or `nil` for an item the parser modelled.
    var verbatimLine: String? {
        switch self {
        case let .directive(text), let .comment(text): text
        default: nil
        }
    }
}
