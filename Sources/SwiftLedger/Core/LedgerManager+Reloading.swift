import Foundation

extension LedgerManager {
    /// `ledger` as the next load reads it from the text it saves as, each
    /// entry under the id it has now, refused when one of `written`, the
    /// entries the edit writes, would be read back as another entry. When
    /// one of `items`, the items the edit adds, removes or replaces, is a
    /// directive, an `account` line or an `include` line, the reading is the ledger; otherwise
    /// only the postings are taken from it (`Journal.withPostings(from:)`).
    ///
    /// Whatever the edit, the saved file is what the next load reads, and
    /// the ledger in memory has to be that reading. A directive line can
    /// change what every entry below it means: an `alias` or `apply
    /// account` line the account it is booked under, a `D` or
    /// `decimal-mark` line what its amounts are worth (issue #145). An entry
    /// changes what a balance assignment below it assigns. And an entry is
    /// written at the end of the file, under whatever is in force there:
    /// an entry put back by an undo replays its own lines, which may have
    /// been read under an `apply account` block it now lands past, and one
    /// built in code writes the names it books, which an `alias` there may
    /// rewrite. Such an entry is refused with
    /// `LedgerError.entryReadsDifferently` rather than written: the ledger
    /// in memory would book it one way and the file another. The parse
    /// keeps the entries in order and mints new ids, so the ids are carried
    /// over by position, and an entry the edit did not reach is still the
    /// value the caller holds. The parse also throws for a file that would
    /// not load, which is what refuses a directive line where it lands, and
    /// a removal that leaves the file unreadable, such as an `end apply
    /// account` whose opening line went.
    ///
    /// A journal read from a file is re-read from it, every file it includes
    /// with it, since a directive line above an `include` line changes what
    /// the included entries mean. Each file is served the text it is about to
    /// be saved as, and a file the journal does not hold yet, named by an
    /// `include` line just added, is read from disk. The ids are carried over
    /// file by file (`Journal.identified(like:)`), so adding or removing an
    /// `include` line leaves the entries of every other file under theirs.
    ///
    /// A journal that came from no file, decoded from JSON say, has only its
    /// top text to read, where an `include` line names a file nobody can
    /// find. When it holds included journals the reading would be the
    /// journal without their entries, so it cannot be read at all. It is
    /// kept as it is when the edit changes how no entry reads, an entry
    /// renamed or a plain `account` line, say, and the edit is refused with
    /// `LedgerError.unreadableInclude` otherwise: an `alias` line or the end
    /// of an `apply account` block would leave the included entries booked
    /// one way in memory and another way by the saved text.
    static func reloaded(
        _ ledger: Ledger, after items: [JournalItem], writing written: [JournalItem],
    ) throws -> Ledger {
        guard ledger.journal.file != nil || ledger.journal.files.count == 1 else {
            guard ledger.journal.readsEntriesAlone, Journal(items: items).readsEntriesAlone else {
                let line = ledger.journal.directives.first { $0.hasPrefix("include") } ?? "include"
                throw LedgerError.unreadableInclude(
                    (try? JournalParser.includeArgument(line, lineNumber: 1)) ?? line,
                    reason: "The journal names no file, so the line cannot be followed to read the edit",
                )
            }
            return ledger
        }
        let files = JournalSerializer().serializedFiles(ledger.journal)
        let journal: Journal
        if let top = ledger.journal.file {
            let texts = Dictionary(
                files.compactMap { entry in entry.file.map { ($0.standardizedFileURL.path, entry.text) } },
                uniquingKeysWith: { first, _ in first },
            )
            journal = try JournalParser().parse(fileAt: top) { file in
                try texts[file.path].map { Data($0.utf8) } ?? Data(contentsOf: file)
            }
        } else {
            journal = try JournalParser().parse(files[0].text)
        }
        let reread = journal.identified(like: ledger.journal)
        let entries = Dictionary(reread.transactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for case let .transaction(entry) in written {
            guard let read = entries[entry.id], read.readsLike(entry) else {
                throw LedgerError.entryReadsDifferently("\(entry.date) \(entry.description)")
            }
        }
        let rebooks = items.contains {
            switch $0 {
            case .directive, .include, .accountDirective: true
            default: false
            }
        }
        let booked = rebooks ? reread.marked(like: ledger.journal) : ledger.journal.withPostings(from: entries)
        return Ledger(journal: booked)
    }
}

extension Journal {
    /// This journal with the edit marks (`Journal.edited`) of `old`, the
    /// one it was read from the text of, file by file: a parse marks no
    /// file edited, and a store that writes text writes only the files that
    /// are. A file `old` does not hold, named by an `include` line just
    /// added, was read from disk and is not marked.
    func marked(like old: Journal) -> Journal {
        var marks: [String: Bool] = [:]
        for file in old.files.dropFirst() {
            guard let path = file.file?.path else { continue }
            marks[path] = (marks[path] ?? false) || file.edited.isSet
        }
        var copy = marked(by: marks)
        copy.edited = old.edited
        return copy
    }

    private func marked(by marks: [String: Bool]) -> Journal {
        var copy = self
        for index in items.indices {
            guard case var .include(included) = items[index] else { continue }
            included.journals = included.journals.map { child in
                var child = child.marked(by: marks)
                child.edited.isSet = child.file.flatMap { marks[$0.path] } ?? false
                return child
            }
            copy.items[index] = .include(included)
        }
        return copy
    }
}

extension Journal {
    /// This journal with each entry's postings as `entries` holds them under
    /// its id, and everything else as it is: the amounts a balance
    /// assignment posts once an edit above it changed what it assigns, with
    /// the lines and comments the journal keeps where they are, so that an
    /// undo still gives the file back byte for byte.
    func withPostings(from entries: [UUID: Transaction]) -> Journal {
        var copy = self
        for index in items.indices {
            switch items[index] {
            case var .transaction(entry):
                guard let read = entries[entry.id], read.postings != entry.postings else { continue }
                entry.postings = read.postings
                copy.items[index] = .transaction(entry)
            case var .include(included):
                included.journals = included.journals.map { $0.withPostings(from: entries) }
                copy.items[index] = .include(included)
            default:
                continue
            }
        }
        return copy
    }
}

extension Journal {
    /// Whether every entry of this journal, and of the files it includes,
    /// reads the same whatever stands around it, and one written at its
    /// end as it would alone: `LedgerManager` then takes an edit of such
    /// entries without reading the saved text again.
    ///
    /// What makes an entry depend on the rest is a line that speaks for
    /// the entries below it or for all of them (`alias`, `apply account`,
    /// `D`, `Y`, `decimal-mark`, an automated rule and whatever else is no
    /// line known to change nothing), a declaration tagged `alias:` or
    /// `lots:`, entries generated from CSV data, an open block comment an
    /// appended entry lands in front of, and an entry that holds a balance
    /// assignment, a lot or an amount written in another unit. The answer
    /// errs toward `false`, which costs a parse and nothing else.
    var readsEntriesAlone: Bool {
        guard csvRules == nil, openBlockCommentIndex == nil else { return false }
        // The lines of a block comment are text, whatever they say.
        let parser = JournalParser()
        var inBlock = false
        return items.allSatisfy { item in
            if case let .directive(text) = item, inBlock || parser.isCommentBlockStart(text) {
                inBlock = !(inBlock && parser.isCommentBlockEnd(text))
                return true
            }
            return switch item {
            case .transaction: item.isEntryReadAlone
            case let .accountDirective(account):
                !Self.declaresTag(account.sourceText) && !Self.declaresTag(account.comment)
            case let .directive(text): Self.changesNoEntry(text)
            case let .include(included): included.journals.allSatisfy(\.readsEntriesAlone)
            // An indented comment line belongs to the declaration above
            // it, and a tag it holds is that declaration's.
            case let .comment(text): !Self.declaresTag(text)
            case .blank: true
            }
        }
    }

    /// Whether `text` may hold the `alias:` or `lots:` tag of a
    /// declaration, which change how entries anywhere in the journal read.
    private static func declaresTag(_ text: String?) -> Bool {
        text.map { $0.contains("alias:") || $0.contains("lots:") } ?? false
    }

    /// Whether a preserved line is one no entry reads differently for: a
    /// `P`, `payee`, `tag` or `commodity` line without those tags, or an
    /// indented line, which belongs to the line above it and is no more
    /// than that one.
    private static func changesNoEntry(_ text: String) -> Bool {
        guard !declaresTag(text) else { return false }
        guard let first = text.utf8.first, first != 0x20, first != 0x09 else { return true }
        let keyword = text.prefix { $0 != " " && $0 != "\t" }
        return ["P", "payee", "tag", "commodity"].contains(String(keyword))
    }
}

extension JournalItem {
    /// The entry this item is, if it is one.
    var transaction: Transaction? {
        if case let .transaction(entry) = self { entry } else { nil }
    }

    /// Whether this is an entry that reads the same wherever it stands in
    /// a journal that `readsEntriesAlone`, and changes what no other entry
    /// posts: one with no balance assignment, no lot, and no name or
    /// amount the file wrote another way than it is booked.
    var isEntryReadAlone: Bool {
        guard let transaction else { return false }
        return transaction.postings.allSatisfy { posting in
            !posting.isAssigned && !posting.isElidedGain && posting.costBasis == nil
                && posting.writtenAmounts == nil && posting.writtenAccountName == nil
        }
    }
}

extension Transaction {
    /// Whether `other` books what this entry books: the same dates, and
    /// postings to the same accounts, of the same kinds, in the same
    /// amounts and on the same dates, in order. How a name or an amount is
    /// spelled is not compared.
    ///
    /// Nor is what a balance assignment posts, or the elided line beside
    /// one: the file writes no amount there, and the amount follows the
    /// balance where the entry lands, which for an entry put back at the
    /// end of the file may be another than it had where it was removed.
    /// The ledger takes those from the reading
    /// (`Journal.withPostings(from:)`). An assignment may be read as more
    /// postings or fewer there too, so its line counts once.
    func readsLike(_ other: Transaction) -> Bool {
        date == other.date && auxDate == other.auxDate && bookedLines == other.bookedLines
    }

    /// What `readsLike(_:)` compares of each posting, with the postings one
    /// line of an assignment's entry computed told as one, without amount.
    private var bookedLines: [[String]] {
        let assigns = postings.contains(where: \.isAssigned)
        var lines: [[String]] = []
        for posting in postings {
            let dates = [posting.date, posting.date2].map { $0.map { "\($0)" } ?? "" }
            var line = [posting.accountName, posting.kind.rawValue] + dates
            if assigns, posting.isAssigned || posting.isElided {
                if lines.last == line { continue }
            } else {
                line += ["\(posting.amount.quantity)", posting.amount.commodity]
            }
            lines.append(line)
        }
        return lines
    }
}
