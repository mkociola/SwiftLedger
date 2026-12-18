// MARK: - Fields the grammar would read back as syntax

import Foundation

extension Transaction {
    /// Refuses a header field the header grammar would read as something
    /// other than the field.
    ///
    /// `JournalSerializer` writes the header as `DATE[=AUX] [*|!] [(CODE)]
    /// DESCRIPTION[  ; COMMENT]`, each field verbatim, and `JournalParser`
    /// reads it back by position, as hledger does: `=` straight after the
    /// date opens a secondary date; `*` or `!` where the status would be is
    /// the status; `(` where the code would be opens a code that runs to the
    /// first `)`, wherever on the line that is, and with no `)` on the line
    /// the parser refuses it; past the code, the first `;` opens the inline
    /// comment, however few spaces precede it; the rest, trimmed, is the
    /// description.
    /// A value that looks like the syntax in front of it is read as that
    /// syntax, and the entry comes back as a different entry, with nothing
    /// downstream to object, or the file SwiftLedger itself has just written
    /// refuses to load at the date.
    ///
    /// The rules are stated exactly as the parser applies them, so that what
    /// the serializer writes in front of a value is what decides whether the
    /// value is safe: a cleared entry described `* Lunch` is written
    /// `* * Lunch` and reads back as itself, and `(CHQ) (note) lunch` is a
    /// code and a description. A description opening with `=` is safe
    /// wherever it stands: the serializer writes a space in front of it, and
    /// a secondary date opens only at an `=` straight after the date (issue
    /// #119). The description and the comment are refused
    /// with whitespace at either end rather than trimmed here, so that the
    /// caller is told and what is stored is what a reload returns; the parser
    /// does not trim a code, so a code may keep its spaces.
    ///
    /// The parser cannot hand `init` one of these: a code it read stopped at
    /// the first `)`, a description it read stopped at the first `;`, a
    /// marker it read went into the status or the date, and every field it
    /// read was trimmed. A code may hold a `;`, since it is read before the
    /// comment is looked for.
    static func validateHeaderSyntax(
        status: ClearingStatus,
        code: String?,
        description: String,
        comment: String?,
    ) throws {
        try requireTrimmed(description, at: "description")
        try requireTrimmed(comment, at: "comment")
        try require(!description.contains(";"), at: "description", rule: "';' opens the inline comment")
        if let code {
            try require(!code.contains(")"), at: "code", rule: "a code runs to the first ')'")
            return
        }
        // Behind a status the serializer writes such a description against
        // the mark, `*(1) x`, where no code opens.
        guard status == .unmarked else { return }
        try require(
            !description.hasPrefix("("), at: "description",
            rule: "with no code and no status in front of it, a description may not open with '(', "
                + "which opens a code",
        )
        try require(
            !description.hasPrefix("*") && !description.hasPrefix("!"), at: "description",
            rule: "with no status and no code in front of it, a description may not open with '*' or '!', "
                + "which mark a status",
        )
    }

    /// Whether the description is written right against the status mark,
    /// `*(note) lunch`: it opens with `(` and no code stands in front of
    /// it, and hledger opens a code only after a space.
    var writesDescriptionAgainstMark: Bool {
        code == nil && status != .unmarked && description.hasPrefix("(")
    }

    /// Refuses a posting field the posting grammar would read as something
    /// other than the field, by the same reasoning as `validateHeaderSyntax`.
    ///
    /// A posting is written `[*|! ]NAME  AMOUNT[  ; COMMENT]`, with a virtual
    /// name inside its delimiters, and read back by position: a `*` or `!` at
    /// the front is the status, whatever follows it, the name runs to the
    /// first run of two spaces or tabs and is trimmed, the rest is the amount
    /// and, from the first `;`, the comment. A real posting with no status of
    /// its own is written bare, so a name opening with `*` or `!` reads as a
    /// status and the rest of the name; and a line inside an entry that opens
    /// with `;` is a comment line before it is anything else, so a bare name
    /// opening with one is not a posting at all and the amount on it stops
    /// counting. Behind a status, and inside a virtual posting's delimiters,
    /// each marker is content, and so is a `#`, `%` or `|` anywhere, as
    /// hledger 2.0 reads them. An empty name leaves the amount to be read as
    /// the name. A run of two spaces or tabs ends a name of any kind, and a
    /// single tab is read as a space, so neither may stand in one.
    ///
    /// A file hands the parser none of these: a marker it read went into the
    /// status, and a `;` line into the comments.
    static func validatePostingSyntax(_ postings: [Posting]) throws {
        for (index, posting) in postings.enumerated() {
            // A name an `alias` booked is never written: the line writes the
            // name it wrote, and the alias may book that to anything, to
            // nothing or to `new  USD` with two spaces, as hledger 2.0 books it.
            if let written = posting.writtenAccountName {
                try validatePostingName(written, of: posting, at: "postings[\(index)].writtenAccountName")
            } else {
                try validatePostingName(posting.accountName, of: posting, at: "postings[\(index)].accountName")
            }
            try requireTrimmed(posting.comment, at: "postings[\(index)].comment")
        }
    }

    /// The rules `validatePostingSyntax` holds a posting's name to, the
    /// booked one and the written one alike, since either may be the one
    /// written on the line.
    private static func validatePostingName(
        _ name: String, of posting: Posting, at field: @autoclosure () -> String,
    ) throws {
        try validateAccountName(name, at: field(), trimmed: posting.kind == .real)
        if posting.kind == .real, (posting.status ?? .unmarked) == .unmarked {
            try require(
                !name.hasPrefix("*") && !name.hasPrefix("!"), at: field(),
                rule: "with no status of its own, a real posting's name may not open with '*' or '!', "
                    + "which mark a status",
            )
            try require(
                !name.hasPrefix(";"), at: field(),
                rule: "with no status of its own, a real posting's name may not open with ';', "
                    + "which marks a comment line",
            )
        }
    }

    /// Refuses a commodity the amount grammar would read as something other
    /// than the commodity, by the same reasoning as `validateHeaderSyntax`.
    ///
    /// `JournalSerializer` writes a symbol bare when the amount grammar reads
    /// it back whole, and in double quotes otherwise
    /// (`JournalParser.written(symbol:)`), as hledger writes one that holds a
    /// space, a digit or punctuation; a price and a balance assertion are
    /// written the same way after `@` and `=`. Between the quotes a symbol
    /// may hold anything but two characters: the quote itself, which ends the
    /// symbol early, and `;`, which the posting grammar reads as opening the
    /// comment before it looks for the quotes, as hledger reads it. Either
    /// would come back from the next parse as a different commodity, or
    /// refuse to load at the posting, and nothing about the entry the caller
    /// built is wrong until it is written. An empty symbol is an amount in
    /// no commodity, which the parser reads from a bare number and the
    /// serializer writes back as one; below a `D` line the file puts such a
    /// number in the commodity the line names, as it does every bare number,
    /// which is the file's rule rather than a fault in the value.
    ///
    /// The parser cannot hand `init` one of these: a symbol it read in quotes
    /// stopped at the first quote, and a bare one at the first `;`.
    ///
    /// A lot's cost is written in the same grammar, and its label in double
    /// quotes, so a label can hold neither a quote nor a line break.
    static func validateCommoditySyntax(_ postings: [Posting]) throws {
        for (index, posting) in postings.enumerated() {
            try requireReadable(posting.amount, at: "postings[\(index)].amount.commodity")
            try requireReadable(posting.price?.amount, at: "postings[\(index)].price.amount.commodity")
            try requireReadable(posting.balanceAssertion, at: "postings[\(index)].balanceAssertion.commodity")
            try requireReadable(posting.costBasis?.cost, at: "postings[\(index)].costBasis.cost.commodity")
            if let label = posting.costBasis?.label {
                try require(
                    !label.contains { $0 == "\"" || $0.isNewline }, at: "postings[\(index)].costBasis.label",
                    rule: "a lot's label is written in double quotes, on the posting's line",
                )
            }
        }
    }

    /// Refuses `amount`'s commodity unless the amount grammar reads it back as
    /// itself, bare or in the quotes the serializer writes for it. A `nil`
    /// amount is a field nothing writes.
    private static func requireReadable(_ amount: Amount?, at field: @autoclosure () -> String) throws {
        guard let symbol = amount?.commodity else { return }
        try require(
            !symbol.contains { $0 == "\"" || $0 == ";" }, at: field(),
            rule: "a '\"' ends a quoted commodity and a ';' opens the comment before the quotes are read, "
                + "so neither can be written in a commodity",
        )
    }

    /// Refuses an `account` directive's name or comment the directive grammar
    /// would read as something other than the field, by the same reasoning as
    /// `validateHeaderSyntax`.
    ///
    /// A directive is written `account NAME[  ; COMMENT]` and read back by
    /// position: the comment opens at the first `;` with two spaces or tabs
    /// in front of it, and the name and the comment are both trimmed. A name
    /// holding that marker comes back cut at it, with the rest as the
    /// comment; a name holding any other run of two spaces or tabs is one
    /// hledger stops reading at, and then refuses the line over, and the one
    /// check on a run refuses both, since the marker opens with one; and an empty
    /// name leaves `account` alone on the line, which the parser keeps as a
    /// line it does not model. The comment runs to the end of the line, so
    /// only its ends matter. Each of these would otherwise come back as a
    /// different directive, or as none, and `Journal.accountDirective(named:)`
    /// would miss the name the caller used.
    ///
    /// The parser cannot hand `init` a marker, an empty name or a value it
    /// would trim. It can hand it a name holding another run, and the file is
    /// then refused at that line, as hledger refuses it.
    static func validateAccountDirectiveSyntax(name: String, comment: String?) throws {
        try validateAccountName(name, at: "name")
        try requireTrimmed(comment, at: "comment")
    }

    /// What every account name is held to, a posting's or a directive's: it
    /// is trimmed, not empty, holds no tab, which the parser reads as a
    /// space, and holds no run of two spaces, which would end it on the line.
    /// A virtual posting's name may have spaces at either end, since its
    /// delimiters keep them (`validatePostingName`).
    static func validateAccountName(
        _ name: String, at field: @autoclosure () -> String, trimmed: Bool = true,
    ) throws {
        if trimmed { try requireTrimmed(name, at: field()) }
        try require(!name.isEmpty, at: field(), rule: "an account name may not be empty")
        try require(!name.contains("\t"), at: field(), rule: "the parser reads a tab in an account name as a space")
        try require(
            !containsWhitespaceRun(name), at: field(),
            rule: "two spaces or tabs in a row end an account name",
        )
    }

    /// Every way two spaces or tabs can stand side by side. A run of two or
    /// more holds one of these. The list is built once: plain substring
    /// searches rather than a regex, and no string built per call, because
    /// this runs on every posting of every entry a file parses.
    private static let whitespacePairs = ["  ", " \t", "\t ", "\t\t"]

    /// Whether `value` holds two spaces or tabs in a row, which is what ends
    /// an account name.
    private static func containsWhitespaceRun(_ value: String) -> Bool {
        // The bytes are asked first: a run needs two of them side by side,
        // and nearly no name has that.
        hasAdjacentBytes(value) { $0 == 0x20 || $0 == 0x09 } && whitespacePairs.contains { value.contains($0) }
    }

    /// Whether two bytes of `value` in a row are ones `matches` takes: a
    /// cheap test that has to pass before a pair of ASCII characters can
    /// be found in it.
    static func hasAdjacentBytes(_ value: some StringProtocol, _ matches: (UInt8) -> Bool) -> Bool {
        var previous = false
        for byte in value.utf8 {
            let current = matches(byte)
            if current, previous { return true }
            previous = current
        }
        return false
    }

    /// Throws `LedgerError.syntaxInField(field, rule:)` unless `holds`. The
    /// field path and the rule are spelled out only when the rule is broken:
    /// these run on every entry a file parses, and the passing path should
    /// not pay to build either.
    private static func require(
        _ holds: Bool, at field: @autoclosure () -> String, rule: @autoclosure () -> String,
    ) throws {
        guard holds else { throw LedgerError.syntaxInField(field(), rule: rule()) }
    }

    /// What the parser trims from either end of a field, held once so that
    /// asking about a value builds nothing.
    private static let trimmed = CharacterSet.whitespaces

    /// Refuses a value the parser would trim, so that what is stored is what
    /// a reload returns. The character set is the parser's own, and it is
    /// asked about the two ends alone, which is all trimming looks at, rather
    /// than building a trimmed copy to compare. A `nil` value is a field
    /// nothing writes, and an empty one has no ends.
    private static func requireTrimmed(_ value: String?, at field: @autoclosure () -> String) throws {
        guard let first = value?.unicodeScalars.first, let last = value?.unicodeScalars.last else { return }
        try require(
            !trimmed.contains(first) && !trimmed.contains(last), at: field(),
            rule: "the parser trims whitespace from either end, so the value may carry none",
        )
    }
}
