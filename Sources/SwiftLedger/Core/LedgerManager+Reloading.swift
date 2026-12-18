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
    /// journal without their entries, so it is kept as it is, unread.
    static func reloaded(
        _ ledger: Ledger, after items: [JournalItem], writing written: [JournalItem],
    ) throws -> Ledger {
        guard ledger.journal.file != nil || ledger.journal.files.count == 1 else { return ledger }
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
        return Ledger(journal: rebooks ? reread : ledger.journal.withPostings(from: entries))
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
