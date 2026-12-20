import Foundation

/// An hledger 2.0 `assert` rule the journal breaks, with every checkpoint it
/// fails at.
public struct AssertRuleFailure: Sendable, Hashable {
    /// The rule's line, as the file writes it.
    public let rule: String
    /// The file the rule is written in, `nil` for a journal read from text.
    public let file: URL?
    /// Where the rule's line is in `file`, or in the text, counting from 1,
    /// as hledger names the line of the rule that failed.
    public let lineNumber: Int
    /// Each checkpoint the rule fails at, in date order, as hledger lists
    /// the periods a rule failed in.
    public let checkpoints: [Checkpoint]

    /// One period the rule was checked over.
    public struct Checkpoint: Sendable, Hashable {
        /// The period's first day, or `nil` from the journal's first entry.
        public let start: JournalDate?
        /// The day after the period's last, or `nil` through the journal's
        /// last entry.
        public let end: JournalDate?
        /// The rows that matched, which a `none` rule fails over. Empty for a
        /// `some` rule, which fails because none did.
        public let rows: [Row]
    }

    /// One account's line of the report a rule is checked against.
    public struct Row: Sendable, Hashable {
        /// The account, clipped to the rule's `depth:`, and `...` for depth 0.
        public let account: String
        /// What the postings in the period add up to, by commodity.
        public let change: [Amount]
        /// What every posting up to the period's end adds up to, by
        /// commodity.
        public let balance: [Amount]
    }
}

public extension Ledger {
    /// Every hledger 2.0 `assert` rule the journal breaks, in the order the
    /// rules are read, an included file's at its `include` line, with relative
    /// dates read from `today`.
    ///
    /// Each rule is checked as hledger 2.0 checks it, like `hledger bal -E
    /// QUERY` (manual, "How assert rules work"): the query's terms select
    /// postings, costs aside; the selected postings are summed per account,
    /// clipped to `depth:`, into each period's change and its balance from
    /// the journal's start; `change:` and `balance:` filter those rows; and a
    /// `none` rule fails where a row is left, a `some` rule where none is.
    /// A rule with no report interval has one checkpoint, over its period or
    /// `date:` span, or the whole journal; one with an interval has one per
    /// period, the journal's span filling what it leaves open, less those
    /// its `skip` lines skip. A rule sees every entry of every file.
    ///
    /// hledger refuses a file with a failing rule and reports the first. The
    /// parser loads it, as it loads a failing balance assertion, so that an
    /// editor can still open the file, and this reports every rule. `today`
    /// is the caller's, never the clock's, so that a check can be repeated.
    func checkAssertRules(today: JournalDate) -> [AssertRuleFailure] {
        let rules = Self.assertRules(in: journal)
        guard !rules.isEmpty else { return [] }
        let entries = queryPostings()
        let dates = entries.joined().map(\.date)
        let journalSpan = dates.min().flatMap { first in dates.max().map { (first, $0.adding(.day, 1)) } }
        return rules.compactMap { written in
            let failing = written.rule.failingCheckpoints(in: entries, journalSpan: journalSpan, today: today)
            return failing.isEmpty
                ? nil : AssertRuleFailure(
                    rule: written.line, file: written.file, lineNumber: written.lineNumber, checkpoints: failing,
                )
        }
    }

    /// The journal's postings as a query reads them, one array per entry, in
    /// file order.
    ///
    /// This is the one place the assert rules read postings from, so that
    /// the postings `Ledger` derives from the journal, as well as those it
    /// writes, are what a rule sees.
    internal func queryPostings() -> [[QueryPosting]] {
        var declarations = AccountDeclarations(journal: journal)
        var lots = LotContext(journal: journal)
        return entries.map { transaction in
            let entryLines = [transaction.comment ?? ""] + transaction.leadingComments.map { String($0.commentText) }
            let entryTags = Tag.all(in: entryLines.joined(separator: "\n"))
            let conversion = lots.conversionTags(of: transaction.postings)
            let places = QueryPosting.displayedPlaces(of: transaction)
            return transaction.postings.enumerated().map { index, posting in
                let hidden: [Tag] = conversion.conversions.contains(index) ? Self.hiddenTag("conversion-posting")
                    : conversion.cost == index ? Self.hiddenTag("cost-posting") : []
                let ownLines = [posting.comment ?? ""] + posting.trailingComments.map { String($0.commentText) }
                let ownTags = Tag.all(in: ownLines.joined(separator: "\n"))
                let tags: [Tag] = declarations.tags(of: posting.accountName)
                    + (declarations.commodityTags[posting.amount.commodity] ?? []) + entryTags + ownTags
                    + Self.lotTags(of: posting) + hidden
                return QueryPosting(
                    transaction: transaction,
                    posting: posting,
                    account: Self.lotAccount(of: posting, formats: journal.commodityFormats),
                    tags: tags,
                    type: declarations.type(of: posting.accountName),
                    amountText: QueryPosting.displayed(
                        posting, formats: journal.commodityFormats, written: places[index],
                    ),
                )
            }
        }
    }

    /// The tags hledger 2.0's lot tracking gives `posting`, each under its
    /// own name and hidden, `_`-prefixed, as `print -a` shows them and a
    /// query matches them, as it matches `conversion-posting` and
    /// `cost-posting` (`LotContext.conversionTags(of:)`): how it read the posting, `ptype:`, and whether it
    /// generated it, split it per lot, or split it off a transfer as a fee.
    private static func lotTags(of posting: Posting) -> [Tag] {
        guard let reading = posting.lotReading, let type = reading.type else { return [] }
        let isFee = reading.isGenerated && type == .dispose
        let marks = [("generated-posting", reading.isGenerated), ("lotsplit-posting", reading.isSplit),
                     ("feesplit-posting", isFee)]
        let tags = [Tag(name: "ptype", value: type.rawValue)] + marks.filter(\.1).map { Tag(name: $0.0, value: "") }
        return tags.flatMap { hiddenTag($0.name, value: $0.value) }
    }

    /// A tag hledger 2.0 adds and hides, which a query matches by its name
    /// with the `_` and without it.
    private static func hiddenTag(_ name: String, value: String = "") -> [Tag] {
        [Tag(name: name, value: value), Tag(name: "_" + name, value: value)]
    }

    /// Every rule of the file tree in reading order, with the `skip` lines
    /// under it, the line it is written on and its file. A line inside a
    /// block comment is text, and a rule built in code that does not read is
    /// one the parser would have refused, so neither counts.
    private static func assertRules(in journal: Journal) -> [WrittenRule] {
        let parser = JournalParser()
        var rules: [WrittenRule] = []
        var inBlockComment = false
        lazy var lines = JournalSerializer().serializedFiles(journal)[0].itemLines
        for (offset, item) in journal.items.enumerated() {
            if case let .include(included) = item {
                rules += included.journals.flatMap { assertRules(in: $0) }
            }
            guard case let .directive(line) = item else { continue }
            if inBlockComment || parser.isCommentBlockStart(line) {
                inBlockComment = !parser.isCommentBlockEnd(line)
                continue
            }
            let read = JournalParser.directive(line)
            guard AssertRule.isRule(read), var rule = try? AssertRule(line: read) else { continue }
            for case let .directive(indented) in journal.items.dropFirst(offset + 1).prefix(while: isIndented) {
                try? rule.read(indented: indented)
            }
            rules.append(WrittenRule(rule: rule, line: line, file: journal.file, lineNumber: lines[offset]))
        }
        return rules
    }

    private struct WrittenRule {
        let rule: AssertRule
        let line: String
        let file: URL?
        let lineNumber: Int
    }

    private static func isIndented(_ item: JournalItem) -> Bool {
        switch item {
        case let .directive(line), let .comment(line): line.first == " " || line.first == "\t"
        default: false
        }
    }
}
