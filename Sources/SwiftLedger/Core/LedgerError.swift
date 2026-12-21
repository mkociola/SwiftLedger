import Foundation

/// Errors thrown by the SwiftLedger library.
public enum LedgerError: Error, Sendable, Equatable {
    // MARK: - Parsing

    case parseError(line: Int, message: String)
    /// An error found at a known place in a journal being read, wrapped around
    /// the error that was thrown there.
    ///
    /// `line` is 1-based and is the line the problem was found on: the
    /// posting's own line for an amount, a price or a balance assertion, and
    /// the line the entry starts on for anything about the entry as a whole,
    /// which is where a reader has to start reading anyway. `entry` is the
    /// header line of the entry the problem is in, so a journal can be
    /// searched by the date and payee somebody wrote rather than by a line
    /// number the next edit moves; it is `nil` for a problem outside any
    /// entry. `underlying` is the error exactly as it was thrown, so a caller
    /// that matched on the cause before goes on matching on it, through
    /// `withoutLocation`.
    ///
    /// Only the parser makes one of these. A `Transaction` built in code has
    /// no line to report and throws the bare error it always threw.
    indirect case inJournal(line: Int, entry: String?, underlying: LedgerError)
    case invalidDate(String)
    case invalidAmount(String)
    /// An amount hledger 2.0 refuses for a reason that has a name, worded
    /// close to hledger's: a number that divides by the other mark than a
    /// `decimal-mark` line declares, or writes the declared one twice, a
    /// bare symbol that would open an amount expression, and an amount
    /// expression 2.0 cannot work out (`$1 + 2 EUR`, `$10 / 0`). The first
    /// associated value is the amount as the file writes it; `reason` says
    /// in words what is wrong with it.
    case unreadableAmount(String, reason: String)
    case multipleElidedPostings
    /// An elided amount has nothing to balance against. An elided posting
    /// spanning several commodities is not this error: it absorbs the
    /// remainder of each one.
    case cannotResolveElision
    /// A `decimal-mark`, `D`, `commodity` or `format` line whose argument
    /// cannot be read: a mark other than `.` or `,`, a `D` sample with no
    /// number in it, a sample with no decimal mark, a keyword with nothing
    /// after it. The first associated value is the directive as the file
    /// writes it; `reason` says in words what it lacks.
    ///
    /// Kept verbatim, such a line declares nothing, and the amounts below it
    /// are read by another mark than the author meant without a word. hledger
    /// refuses the file at the line, and so does the parser.
    case unreadableDirective(String, reason: String)
    /// An `include` line names no file that can be read: nothing matches the
    /// path or glob, or a file it matches cannot be opened (on iOS, one outside
    /// the folder the app was given access to). The first associated value is
    /// the path as the line writes it; `reason` says what went wrong.
    ///
    /// Loading the rest of the journal without the file would show balances
    /// that leave out every entry in it, with nothing to say so, so the load
    /// is refused instead, and a caller can match on this to ask for access.
    ///
    /// `LedgerManager` throws it too for an edit of a journal that came from
    /// no file, decoded from JSON say, and holds the entries of included
    /// files, when the edit changes how entries read: an `alias` line, the
    /// end of an `apply account` block. The `include` line cannot be followed
    /// to read the included entries again, and leaving them as they were
    /// would book them otherwise than the saved text does, so nothing is
    /// written. A journal loaded from its file takes the edit.
    case unreadableInclude(String, reason: String)
    /// An error found inside a file an `include` line reads, wrapped around
    /// the error found there. The first associated value is the full path of
    /// that file, as hledger names it; `underlying` is the error located in
    /// that file, its line counted in that file. The whole is itself located
    /// at the `include` line of the file that read it.
    indirect case inIncludedFile(String, underlying: LedgerError)
    /// An edit or a removal reached an entry generated from CSV data that an
    /// `include` line reads (`Journal.isGenerated(_:)`). The associated value
    /// is the full path of the CSV file, or of the rules file when no data
    /// file was found. The entry is no text in any journal file: the CSV and
    /// its rules make it afresh on every load, so a change to it has nowhere
    /// to be written, and `LedgerManager` refuses one rather than drop it on
    /// the next load.
    case generatedEntry(String)
    /// A replacement leaves out a lot the entry it replaces wrote, after an
    /// amount, `10 AAPL {$50}`, or in a lot subaccount's name, which the
    /// associated value quotes. The lot decides what the units cost and
    /// which disposal they answer, and nothing else in the entry records
    /// it, so `LedgerManager.replace(_:with:allowingDroppedLots:)` refuses
    /// the edit rather than write the entry without it, unless told the lot
    /// is dropped on purpose. A replacement that carries the lot over,
    /// as `Posting.costBasis` or under the same account name, or puts
    /// another lot in its place, is written.
    case droppedCostBasis(String)
    /// An entry `LedgerManager` was asked to add or to put in another's
    /// place would be read back from the saved file as another entry than
    /// the one it was handed: under an `alias` or `apply account` line, a
    /// `Y` or `decimal-mark` line, or a `comment` block in force where it
    /// lands, its accounts, dates or amounts come back otherwise. The
    /// associated value is the entry's date and description. The ledger
    /// in memory and the file would disagree from then on, so nothing is
    /// written.
    case entryReadsDifferently(String)

    // MARK: - Transaction

    case unbalancedTransaction(commodity: String, imbalance: Decimal)
    /// The bracketed (balanced virtual) postings of a transaction do not sum
    /// to zero among themselves. Real postings are checked separately and
    /// report `unbalancedTransaction`; parenthesised postings are never
    /// checked at all.
    case unbalancedBracketedPostings(commodity: String, imbalance: Decimal)
    /// A real posting is named a matched pair of parentheses or brackets
    /// (`(old)`, `[Reserved]`). A real posting's name is written bare, so the
    /// line would be the line a virtual posting writes and the next parse
    /// would read the name back as virtual, leaving the real group short and
    /// the whole file unloadable. Virtual and balanced virtual postings are
    /// unaffected: their delimiters are added on top of whatever the name is.
    case unwritableAccountName(String)
    /// An account name hledger 2.0 refuses to read: one with an empty part,
    /// `a::b`, `:a` or `a:`. The first associated value is the name;
    /// `reason` says which rule it broke. A posting's account whose final
    /// part is in braces and is not a lot name is a lot error hledger skips
    /// under `-I`, reported by `Ledger.checkLots()` instead.
    ///
    /// hledger 1 read it as a plain name. hledger 2.0 is the reference, so
    /// a file holding one is refused at the line, and a name built in code
    /// is refused by `Transaction.init` or `AccountDirective.init`, since the
    /// next parse would refuse the line it is written on (issue #151).
    case invalidAccountName(String, reason: String)

    /// A field a journal has to write on one line contains a line break. The
    /// associated value is the path of the field on the transaction, spelled
    /// the way a caller reaches it: `"description"`, `"code"`, `"comment"`,
    /// `"leadingComments[0]"`, `"postings[1].accountName"`,
    /// `"postings[1].comment"`, `"postings[1].trailingComments[2]"`; or on
    /// the account directive: `"name"`, `"comment"`.
    ///
    /// `JournalSerializer` writes every one of those values verbatim, so a
    /// break inside one puts the rest of the value on a line of its own, where
    /// the next parse reads it as something else: a directive under the
    /// header, a lone elided posting in the body. A dated line with no
    /// postings being a valid entry, nothing downstream objects, and the
    /// amounts that followed the broken line stop counting without a word.
    ///
    /// The parser takes the line ending off every line before it reads
    /// anything out of it, so a file with Unix or with Windows endings never
    /// hands one of these back. A `\r` anywhere else on a line is not a line
    /// ending, and the file refuses to load with this same error naming the
    /// field it landed in, rather than being mended into text nobody wrote.
    /// Everything else that reaches here is a transaction or a directive
    /// built in code, or decoded from JSON SwiftLedger did not write: a caller
    /// who forgot to strip the newlines out of pasted input hears about it
    /// from the entry it typed, instead of from a file that quietly stopped
    /// saying what it used to.
    case lineBreakInField(String)

    /// A field a journal writes bare into a position the header or posting
    /// grammar reads by rule, holding a value that rule reads as something
    /// else: a code holding `)`, a description opening `*` with no status
    /// written in front of it, an account name holding two spaces. The entry
    /// would come back from the next parse as a different entry, with no
    /// error anywhere, so `Transaction.init` refuses it instead; the rules,
    /// and why each is positional, are stated where it checks them. The first
    /// associated value is the path of the field, spelled the way
    /// `lineBreakInField` spells it; `rule` says in words which rule the
    /// value broke.
    case syntaxInField(String, rule: String)

    // MARK: - Commodity

    case commodityMismatch(String, String)

    // MARK: - Store

    case storeError(String)
}

extension LedgerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .parseError(line, msg):
            "Parse error on line \(line): \(msg)"
        case let .inJournal(line, entry, underlying):
            "\(Self.place(line: line, entry: entry)): \(underlying.localizedDescription)"
        case let .invalidDate(string):
            "Invalid date: '\(string)'"
        case let .invalidAmount(string):
            "Invalid amount: '\(string)'"
        case let .unreadableAmount(string, reason):
            "Invalid amount '\(string)': \(reason)"
        case .multipleElidedPostings:
            "A transaction may have at most one posting with an elided amount"
        case .cannotResolveElision:
            "Cannot resolve elided amount: no explicit amount to balance it against"
        case let .unreadableDirective(directive, reason):
            "Directive '\(directive)' cannot be read: \(reason)"
        case let .unreadableInclude(path, reason):
            "Could not follow include \(path): \(reason)"
        case let .inIncludedFile(path, underlying):
            "In \(path): \(underlying.localizedDescription)"
        case let .generatedEntry(path):
            "This entry is generated from the CSV data in \(path) and has no lines of its own to change"
        case let .droppedCostBasis(lot):
            "The replacement leaves out the lot \(lot) the entry writes"
        case let .entryReadsDifferently(header):
            "The entry '\(header)' would be read back from the file as another entry where it would be written"
        case let .unbalancedTransaction(commodity, imbalance):
            "Transaction is unbalanced in \(commodity.isEmpty ? "its bare numbers" : commodity): off by \(imbalance)"
        case let .unbalancedBracketedPostings(commodity, imbalance):
            "Balanced virtual postings are off by \(imbalance) in \(commodity)"
        case let .unwritableAccountName(name):
            "Account name '\(name)' cannot be written: a real posting's name may not be "
                + "a matched pair of parentheses or brackets"
        case let .invalidAccountName(name, reason):
            "Account name '\(name)' cannot be read: \(reason)"
        case let .lineBreakInField(field):
            "Field '\(field)' contains a line break and cannot be written on one line"
        case let .syntaxInField(field, rule):
            "Field '\(field)' would not read back as written: \(rule)"
        case let .commodityMismatch(first, second):
            "Commodity mismatch: '\(first)' vs '\(second)'"
        case let .storeError(msg):
            "Store error: \(msg)"
        }
    }
}

public extension LedgerError {
    /// The line of the journal the error was found on, where one is known.
    ///
    /// An error about a value rather than about a file has none: a transaction
    /// built in code is unbalanced wherever the caller built it.
    var line: Int? {
        switch self {
        case let .inJournal(line, _, _): line
        case let .parseError(line, _): line
        default: nil
        }
    }

    /// The error with the place it was found taken off it.
    ///
    /// What went wrong and where it went wrong are separate questions, and a
    /// caller deciding what to do about a journal asks the first one: this is
    /// the same error whether it was thrown over a file or over a transaction
    /// built in code. An error found in an included file is located twice,
    /// at the `include` line and inside the file, so the wrappers are taken
    /// off until none is left.
    var withoutLocation: LedgerError {
        switch self {
        case let .inJournal(_, _, underlying), let .inIncludedFile(_, underlying): underlying.withoutLocation
        default: self
        }
    }

    /// How a located error names the place it was found, ahead of what it
    /// found there.
    private static func place(line: Int, entry: String?) -> String {
        guard let entry else { return "Line \(line)" }
        return "Line \(line), \"\(entry)\""
    }
}
