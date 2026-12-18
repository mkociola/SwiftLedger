import Foundation

/// An immutable, balanced journal transaction.
///
/// A transaction is a dated financial event recorded as a list of postings.
/// The real postings must sum to zero for each commodity present, and so must
/// the bracketed (balanced virtual) ones among themselves; a parenthesised
/// posting is exempt from both, which is the whole point of the parentheses.
/// Those invariants are enforced at construction time. They are the only rule
/// on how many postings there may be: none at all sums to zero, so a dated
/// line with nothing but a description is a transaction, and so is a single
/// posting of zero. Both are what ledger and hledger accept, and a bare dated
/// line is a common way to keep a note in a journal.
///
/// A transaction also has to fit back on the page it came from: a journal
/// writes the description, the code, an inline comment, every account name,
/// every commodity a posting line carries and each full-line comment in
/// `leadingComments` and `Posting.trailingComments` on one line apiece, so
/// none of them may hold a line break. `LedgerError.lineBreakInField` names
/// the field that does, an index into those arrays included, and it is the
/// first thing `init` checks.
/// Each of those values is also written bare into a position the header or
/// posting grammar reads by rule, so a value that looks like the syntax around
/// it, a code holding `)`, a description opening `*` with no status written in
/// front of it, an account name holding two spaces, would come back from the
/// next parse as a different entry. `LedgerError.syntaxInField` refuses one,
/// naming the field and the rule, and is the second thing `init` checks.
///
/// `Posting.kind` is what tells the three apart, and it takes part in
/// `Posting ==`: two postings that differ only in their delimiters are not the
/// same posting.
///
/// A posting that carries a price balances at that price rather than at face
/// value (`Posting.balancingAmount`), which is what lets a two-commodity trade
/// net to zero: `10 AAPL @ $150.00` against `$-1,500.00` balances, because the
/// share leg counts as the $1,500 it cost. Balance assertions take no part in
/// this — they are preserved, never checked.
///
/// Use `JournalParser` to build transactions from plain-text `.ledger` files,
/// which also resolves elided amounts before constructing `Transaction`
/// objects. An elided amount absorbs the remainder of every commodity its
/// group leaves over, so one elided line in an entry written in two
/// commodities arrives here as two postings of the same account, one per
/// commodity. The parser follows hledger where hledger and ledger-cli differ:
/// an elided `(account)` posting is in no balancing group, so it reads as zero
/// rather than absorbing what the real postings leave over.
/// A transaction that comes back from the parser also carries the lines it was
/// read from, in `sourceText`, so that leaving it alone leaves the file alone.
public struct Transaction: Identifiable, Sendable, Codable, Hashable {
    public private(set) var id: UUID
    /// The effective date of the transaction.
    public let date: JournalDate
    /// Optional auxiliary/effective date (ledger `=` syntax).
    public let auxDate: JournalDate?
    /// Transaction-level clearing status.
    public let status: ClearingStatus
    /// Optional transaction code (e.g. cheque number), stored in `(…)`.
    public let code: String?
    /// Human-readable description / payee.
    public let description: String
    /// The postings (must balance to zero per commodity).
    public internal(set) var postings: [Posting]
    /// Inline comment on the transaction header line.
    public let comment: String?
    /// Full-line comments written between the header line and the first
    /// posting.
    ///
    /// Each element is the source line **verbatim**, indentation and `;`
    /// marker included, so the original layout survives a serialisation
    /// round-trip. Comments appearing lower down are attached to the posting
    /// above them as `Posting.trailingComments`.
    public let leadingComments: [String]

    /// The lines this transaction was parsed from, **verbatim**, or `nil` when
    /// it was not parsed from a file.
    ///
    /// A journal is a text file people keep in version control and read diffs
    /// of. Formatting every transaction on every save turns a one-line edit
    /// into a whole-file rewrite, so a transaction that came out of the parser
    /// and was not touched is written back exactly as it came in — trailing
    /// zeros, thousands separators, hand-aligned columns, elided amounts and
    /// all. This is the same guarantee `JournalItem.directive` already gives
    /// unmodelled lines, extended to the lines SwiftLedger does understand.
    ///
    /// Holding source text is what makes "untouched" decidable. Nothing but
    /// the parser can set it, every other way of making a `Transaction` leaves
    /// it `nil`, and a transaction rebuilt through `init` to change a posting
    /// therefore loses it and is formatted afresh. It cannot go stale.
    ///
    /// It is not part of the value: two transactions recording the same event
    /// are equal whatever text either was read from, and it is not encoded, so
    /// a transaction that has been through JSON is formatted like any other
    /// transaction built in code.
    public private(set) var sourceText: String?

    /// The comment lines written directly above this entry, verbatim, which
    /// hledger 2.0 counts as part of it. `Journal` keeps them as `.comment`
    /// items and keeps this copy in step; it is how `Journal.append(_:)` puts
    /// them back after `Journal.remove(_:)` took them with the entry. Not
    /// part of the value, and not encoded.
    public internal(set) var precedingComments: [String] = []

    /// The postings as the file writes them, in an entry `Ledger` derived
    /// from this one by tracking its lots, whose `postings` then hold what
    /// hledger 2.0 reads (`Ledger+Lots.swift`), or `nil` in an entry as the
    /// journal holds it. Equality, hashing and encoding go by these, so the
    /// derived entry is the one it was derived from, and handed back to
    /// `LedgerManager.remove(_:)` or `replace(_:with:)` it finds it.
    var writtenPostings: [Posting]?
    /// The digits the file wrote each of `postings` with, which the parser
    /// alone knows: the lot engine checks a written gain at the places its
    /// entry writes the gain's commodity with. Not part of the value.
    var writtenDigits: [WrittenDigits]?

    /// Creates a validated transaction.
    ///
    /// Any number of postings is allowed, none included, as long as every
    /// commodity present nets to zero in each balancing group. A lone posting
    /// of zero therefore builds; a lone posting of anything else does not, and
    /// says which commodity it is off in rather than counting postings at the
    /// caller.
    ///
    /// A group left in exactly two commodities of opposite sign, with no price,
    /// is an exchange and balances, and a commodity counts as netting to zero
    /// within half of the last decimal place the entry writes it in; see
    /// `BalanceVerdict`.
    ///
    /// An entry that holds a lot balances by what its journal declares, a
    /// Gain or liability account type or a commodity tagged `lots:`, and a
    /// commodity alias's amounts by the digits the journal writes it with,
    /// so an entry rebuilt for `LedgerManager.replace(_:with:)` passes the
    /// journal it goes into as `journal`. Without one, accounts are typed by
    /// their names alone, no commodity is tracked, and each number is held to
    /// the digits it needs.
    ///
    /// - Throws: `LedgerError.lineBreakInField` if a field a journal writes
    ///   on one line contains a line break: the description, the code, an
    ///   inline comment, an account name, the commodity of a posting's
    ///   amount, price or balance assertion, or one of the full-line comments
    ///   in `leadingComments` or `Posting.trailingComments`,
    ///   `LedgerError.syntaxInField` if the header or posting grammar would
    ///   read a field back as something other than the field, by the rules
    ///   `validateHeaderSyntax`, `validatePostingSyntax` and
    ///   `validateCommoditySyntax` state,
    ///   `LedgerError.unbalancedTransaction` if the real postings do
    ///   not sum to zero for any commodity,
    ///   `LedgerError.unbalancedBracketedPostings` if the balanced virtual ones
    ///   do not sum to zero among themselves,
    ///   `LedgerError.unwritableAccountName` if a posting is named a
    ///   matched pair of parentheses or brackets,
    ///   `LedgerError.invalidAccountName` if a posting's name has an empty
    ///   part or a final part in braces that is no lot name, by the rules
    ///   `validateAccountNameParts` states, or
    ///   `LedgerError.invalidDate` if a posting's comment writes a date that
    ///   is no date, as `Posting.writtenDates` reads it.
    public init(
        id: UUID = UUID(),
        date: JournalDate,
        auxDate: JournalDate? = nil,
        status: ClearingStatus = .unmarked,
        code: String? = nil,
        description: String,
        postings: [Posting],
        comment: String? = nil,
        leadingComments: [String] = [],
        balancedIn journal: Journal? = nil,
    ) throws {
        try self.init(
            id: id,
            date: date,
            auxDate: auxDate,
            status: status,
            code: code,
            description: description,
            postings: Self.written(postings),
            comment: comment,
            leadingComments: leadingComments,
            written: nil,
            formats: journal?.commodityFormats,
            lots: journal.map(LotContext.init(journal:)) ?? LotContext(),
        )
    }

    /// The parser's way in: the same checks, with the balance measured at the
    /// digits the file wrote, which only the parser knows. `written` is index
    /// for index with `postings`. `nil` is a transaction built in code, held
    /// to the digits each number needs. An entry generated from CSV data is
    /// never written, so `checkingSyntax` false lets its fields hold what
    /// the CSV holds, `;` and line breaks included, as hledger keeps them.
    /// Its account names are still held to `validateAccountNameParts`, since
    /// hledger refuses a record that names an account with an empty part.
    /// A posting comment of such an entry that writes no readable date dates
    /// nothing, as hledger 2.0 passes over `date:2026-02-30` in CSV data.
    init(
        id: UUID = UUID(),
        date: JournalDate,
        auxDate: JournalDate? = nil,
        status: ClearingStatus = .unmarked,
        code: String? = nil,
        description: String,
        postings: [Posting],
        comment: String? = nil,
        leadingComments: [String] = [],
        written: [WrittenDigits]?,
        checkingSyntax: Bool = true,
        formats: [String: CommodityFormat]? = nil,
        lots: LotContext = LotContext(),
        checkingBalance: Bool = true,
    ) throws {
        self.id = id
        self.date = date
        self.auxDate = auxDate
        self.status = status
        self.code = code
        self.description = description
        self.postings = try postings.map { posting in
            guard checkingSyntax else { return (try? posting.datedByComments(year: date.year)) ?? posting }
            return try posting.datedByComments(year: date.year)
        }
        self.comment = comment
        self.leadingComments = leadingComments
        writtenDigits = written
        if checkingSyntax { try requireWritable() }
        try Self.validateAccountNameParts(postings)
        if checkingBalance { try Self.requireBalanced(postings, written: written, formats: formats, lots: lots) }
    }

    // MARK: - Equality

    /// Two transactions are equal when they record the same event — `id`
    /// included, so a copy equals its original and a re-entry does not.
    ///
    /// `sourceText` and `precedingComments` are excluded on purpose.
    /// Comparing either would make a parsed transaction unequal to the
    /// identical one a caller reconstructs, and `Journal.remove(_:)` finds
    /// items by value: removing a transaction would start depending on
    /// whether the caller happened to hold the parsed copy. An entry `Ledger`
    /// derived by tracking lots compares by what it was read as too, so that
    /// a sale whose gain an earlier edit changed is a new value to a list
    /// that redraws what changed; `Journal` and `LedgerManager` find the
    /// entry it was derived from by the postings its file writes
    /// (`asWritten`).
    public static func == (lhs: Transaction, rhs: Transaction) -> Bool {
        lhs.id == rhs.id
            && lhs.date == rhs.date
            && lhs.auxDate == rhs.auxDate
            && lhs.status == rhs.status
            && lhs.code == rhs.code
            && lhs.description == rhs.description
            && lhs.postings == rhs.postings
            && lhs.writtenPostings == rhs.writtenPostings
            && lhs.comment == rhs.comment
            && lhs.leadingComments == rhs.leadingComments
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(date)
        hasher.combine(description)
        hasher.combine(postings)
    }

    // MARK: - Internal

    /// A copy of this transaction tagged with the source lines it was parsed
    /// from.
    ///
    /// Internal, and the only way `sourceText` is ever set: only the parser
    /// knows which lines produced a transaction, and only a transaction that
    /// nothing has changed since may claim them.
    func taggedWithSource(_ text: String) -> Transaction {
        var copy = self
        copy.sourceText = text
        return copy
    }

    /// The same transaction under `id`. `LedgerManager` reads the journal
    /// again after a directive edit, and the parse mints a new id for every
    /// entry, where the caller still holds the old ones.
    func identified(as id: UUID) -> Transaction {
        var copy = self
        copy.id = id
        return copy
    }

    // MARK: - Private

    /// Refuses a field a journal cannot write on one line.
    ///
    /// A journal writes the description, the code, each comment and every
    /// account name on a line of its own, and every commodity a posting line
    /// carries (its amount's, its price's and its balance assertion's) on the
    /// line of the posting, and `JournalSerializer` writes each of them
    /// verbatim, so a break inside one puts the rest of the value on a
    /// line by itself, where the next parse reads it as something else: a
    /// directive under the header, a lone elided posting in the body. A dated
    /// line with no postings being a valid entry, nothing downstream objects,
    /// and the amounts below the broken line stop counting in silence. This is
    /// the last place the field still has a name to report.
    ///
    /// Checked before the balance, because a value that cannot be written is
    /// the more basic complaint of the two, and every posting kind is checked:
    /// a virtual posting's name goes inside its delimiters on one line just
    /// the same.
    ///
    /// Only `\n` and `\r` count. `\n` is what `JournalParser` splits a file
    /// on, and `\r` is the other half of a Windows line ending and what an
    /// editor draws as a break, so a stray one turns into a real `\n` the
    /// first time the file is saved somewhere else. `Character.isNewline` and
    /// `CharacterSet.newlines` would also match U+000B, U+000C, U+0085, U+2028
    /// and U+2029, which nothing reading this format treats as a line break,
    /// so either of them would refuse a value that round-trips perfectly well
    /// and would refuse a parsed file that happens to contain one.
    private static func validateLineBreaks(
        description: String,
        code: String?,
        comment: String?,
        leadingComments: [String],
        postings: [Posting],
    ) throws {
        try requireOneLine(description, at: "description")
        try requireOneLine(code, at: "code")
        try requireOneLine(comment, at: "comment")
        for (index, text) in leadingComments.enumerated() {
            try requireOneLine(text, at: "leadingComments[\(index)]")
        }
        for (index, posting) in postings.enumerated() {
            try requireOneLine(posting.accountName, at: "postings[\(index)].accountName")
            try requireOneLine(posting.writtenAccountName, at: "postings[\(index)].writtenAccountName")
            try requireOneLine(posting.amount.commodity, at: "postings[\(index)].amount.commodity")
            try requireOneLine(posting.price?.amount.commodity, at: "postings[\(index)].price.amount.commodity")
            try requireOneLine(
                posting.balanceAssertion?.commodity, at: "postings[\(index)].balanceAssertion.commodity",
            )
            try requireOneLine(posting.comment, at: "postings[\(index)].comment")
            for (commentIndex, text) in posting.trailingComments.enumerated() {
                try requireOneLine(text, at: "postings[\(index)].trailingComments[\(commentIndex)]")
            }
        }
    }

    /// Throws `LedgerError.lineBreakInField(field)` when `value` holds a line
    /// break, and passes a `nil` value, which is a field nothing writes.
    ///
    /// The test reads unicode scalars because Swift folds `"\r\n"` into a
    /// single `Character` that is neither `"\n"` nor `"\r"`, so
    /// `"a\r\nb".contains("\n")` is `false` and a `Character`-based check
    /// would wave through the one spelling every Windows editor produces.
    ///
    /// `AccountDirective.init` puts its two fields through the same test, so
    /// what counts as a break is decided in one place.
    static func requireOneLine(_ value: String?, at field: @autoclosure () -> String) throws {
        guard let value else { return }
        guard !value.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) else {
            throw LedgerError.lineBreakInField(field())
        }
    }

    /// Refuses a real posting a journal would read back as a virtual one.
    ///
    /// `(old)` is a legal `String` and an illegal account name: a real
    /// posting's name is written bare, so the line `JournalSerializer`
    /// produces for it is the line a virtual posting writes, and the next
    /// parse puts the amount in the wrong balancing group, so the file
    /// SwiftLedger itself has just written no longer loads, with an error that
    /// names a commodity and not the account. Refusing the one entry is what
    /// keeps the whole file readable, and a name is the only place this can be
    /// caught, since nothing about the posting is wrong once it is written.
    ///
    /// A virtual posting named `(old)` is refused too: the parser books
    /// `((old))` under the name inside every pair, `old`, as hledger 2.0 does.
    private static func validateAccountNames(_ postings: [Posting]) throws {
        for posting in postings {
            if isWrapped(posting.accountName) { throw LedgerError.unwritableAccountName(posting.accountName) }
            if posting.kind == .real, let written = posting.writtenAccountName, isWrapped(written) {
                throw LedgerError.unwritableAccountName(written)
            }
        }
    }

    /// Refuses this transaction when a journal cannot write it, with the
    /// error `init` throws for such a field. An entry generated from CSV
    /// data may hold a line break or a `*` hledger keeps from the CSV, which
    /// is no fault while it stays where the CSV puts it, and corrupts the
    /// file it is written into, or a posting comment whose date tag holds no
    /// date, which a journal refuses.
    func requireWritable() throws {
        for posting in postings {
            _ = try posting.datedByComments(year: date.year)
        }
        try Self.validateLineBreaks(
            description: description, code: code, comment: comment,
            leadingComments: leadingComments, postings: postings,
        )
        try Self.validateHeaderSyntax(status: status, code: code, description: description, comment: comment)
        try Self.validatePostingSyntax(postings)
        try Self.validateCommoditySyntax(postings)
        try Self.validateAccountNames(postings)
    }
}
