import Foundation
@testable import SwiftLedger
import Testing

/// Comment lines directly above an entry belong to it, as hledger 2.0 prints
/// them with it (issue #151). They stay `.comment` items of the journal, and
/// the entry carries a copy (`Transaction.precedingComments`), so removing the
/// entry takes them away and appending it again puts them back.
@Suite("comment lines above an entry") struct PrecedingCommentTests {
    private static let entry = "2024-01-02 Lunch\n    Expenses:Food  $5\n    Assets:Cash"

    private static func lunch(_ text: String) throws -> Transaction {
        try #require(JournalParser().parse(text).transactions.last)
    }

    /// Each text ends in the lunch entry. What hledger 2.0 prints above it is
    /// what the entry carries: a blank line, a line of nothing but spaces, a
    /// directive or a block comment ends the run, and an indented comment
    /// under a block that takes indented lines is the block's.
    private static let attachments: [(above: String, comments: [String])] = [
        ("; one\n# two\n* three\n", ["; one", "# two", "* three"]),
        ("  ; indented\n\t# tab\n", ["  ; indented", "\t# tab"]),
        ("; above a blank\n\n", []),
        ("; above spaces\n   \n", []),
        ("; above a directive\nP 2024-01-01 X $1\n", []),
        ("P 2024-01-01 X $1\n  ; under a price\n", ["  ; under a price"]),
        ("comment\nparked\nend comment\n", []),
        ("account Expenses:Food\n  ; the account's\n", []),
        ("account Expenses:Food\n  ; the account's\n; the entry's\n  ; the entry's too\n", [
            "; the entry's", "  ; the entry's too",
        ]),
        ("commodity $1.00\n  ; the commodity's\n", []),
        ("assert none  Expenses:Rent\n  ; the rule's\n", []),
        ("assert none monthly  Expenses:Rent\n    skip 2024-02\n  ; the rule's\n", []),
        ("~ monthly\n    Expenses:Food  $5\n    Assets:Cash\n  ; the periodic entry's\n", []),
        ("; the comment's\n   \n  ; the entry's\n", ["  ; the entry's"]),
        ("2024-01-01 Coffee\n    Expenses:Food  $2\n    Assets:Cash\n; between\n", ["; between"]),
    ]

    @Test(arguments: attachments)
    func `the comment lines hledger attaches are the entry's`(above: String, comments: [String]) throws {
        #expect(try Self.lunch(above + Self.entry).precedingComments == comments)
    }

    @Test
    func `removing an entry removes its comments and appending it puts them back`() throws {
        let text = "; kept\n\n; the entry's\n" + Self.entry + "\n"
        var journal = try JournalParser().parse(text)
        let lunch = try #require(journal.transactions.first)
        let done1 = journal.remove(.transaction(lunch))
        #expect(done1)
        #expect(JournalSerializer().serialize(journal) == "; kept\n\n")
        journal.append(.transaction(lunch))
        #expect(JournalSerializer().serialize(journal) == "; kept\n\n\n; the entry's\n" + Self.entry)
        #expect(journal.transactions.first?.precedingComments == ["; the entry's"])
    }

    /// An entry appended under a comment the journal already ends with
    /// does not take it, so undoing the append by removing the entry leaves
    /// the comment, and the file, as they were.
    @Test
    func `an entry appended under a comment leaves it when removed`() throws {
        let parsed = try Self.lunch(Self.entry)
        let built = try Transaction(date: parsed.date, description: "Lunch", postings: parsed.postings)
        var journal = Journal(items: [.comment("; note")])
        journal.append(.transaction(built))
        let held = try #require(journal.transactions.first)
        #expect(held.precedingComments == [])
        let removed = journal.remove(.transaction(built))
        #expect(removed)
        #expect(journal.items == [.comment("; note")])
    }

    /// An indented comment of an entry appended under another entry would
    /// be read as that entry's posting comment, so it is written flush left.
    @Test
    func `an entry appended again keeps its indented comments`() throws {
        let text = "P 2024-01-01 X $1\n  ; under a price\n" + Self.entry
            + "\n2024-01-03 Coffee\n    Expenses:Food  $2\n    Assets:Cash"
        var journal = try JournalParser().parse(text)
        let lunch = try #require(journal.transactions.first)
        let removed = journal.remove(.transaction(lunch))
        #expect(removed)
        journal.append(.transaction(lunch))
        let reread = try JournalParser().parse(JournalSerializer().serialize(journal))
        #expect(reread.transactions.map(\.precedingComments) == [[], ["; under a price"]])
        #expect(reread.transactions.first?.postings.last?.trailingComments == [])
        let removedAgain = journal.remove(.transaction(lunch))
        #expect(removedAgain)
        #expect(JournalSerializer().serialize(journal) == "P 2024-01-01 X $1\n" + text.split(separator: "\n").suffix(3)
            .joined(separator: "\n"))
    }

    /// A replacement stands where the entry stood, under its comments, and
    /// carries them; replacing it back leaves them where they are.
    @Test
    func `replacing an entry keeps its comments above the replacement`() throws {
        let text = "; the entry's\n" + Self.entry
        var journal = try JournalParser().parse(text)
        let lunch = try #require(journal.transactions.first)
        let edited = try Transaction(date: lunch.date, description: "Dinner", postings: lunch.postings)
        let done3 = journal.replace(.transaction(lunch), with: .transaction(edited))
        #expect(done3)
        #expect(journal.transactions.first?.precedingComments == ["; the entry's"])
        #expect(JournalSerializer().serialize(journal).hasPrefix("; the entry's\n2024-01-02 Dinner\n"))
        let done4 = journal.replace(.transaction(edited), with: .transaction(lunch))
        #expect(done4)
        #expect(JournalSerializer().serialize(journal) == text)
    }

    /// Equality is about the event, not the lines around it.
    @Test
    func `equality ignores the comments above an entry`() throws {
        let with = try Self.lunch("; a note\n" + Self.entry)
        let without = try Self.lunch(Self.entry).identified(as: with.id)
        #expect(with.precedingComments != without.precedingComments)
        #expect(with == without)
        #expect(with.hashValue == without.hashValue)
    }

    /// Taking out the blank line between a comment and an entry makes the
    /// comment the entry's, and taking out the comment makes it no longer so.
    @Test
    func `removing a line between keeps the entry's copy in step`() throws {
        var journal = try JournalParser().parse("; a note\n\n" + Self.entry)
        #expect(journal.transactions.first?.precedingComments == [])
        let done5 = journal.remove(.blank)
        #expect(done5)
        #expect(journal.transactions.first?.precedingComments == ["; a note"])
        let done6 = journal.remove(.comment("; a note"))
        #expect(done6)
        #expect(journal.transactions.first?.precedingComments == [])
    }

    /// A journal that went through JSON reads its entries' comments off the
    /// items again, so removing and appending an entry still restores them.
    @Test
    func `a decoded journal's entries carry their comments`() throws {
        let journal = try JournalParser().parse("; a note\n" + Self.entry)
        let decoded = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
        #expect(decoded.transactions.first?.precedingComments == ["; a note"])
    }

    @Test
    func `undoing an add keeps a comment the file ended with`() throws {
        let text = "2024-01-01 Coffee\n    Expenses:Food  $2\n    Assets:Cash\n\n; reconcile January"
        let store = try InMemoryLedgerStore(ledger: Ledger(journal: JournalParser().parse(text)))
        let manager = try LedgerManager(store: store)
        let lunch = try Self.lunch(Self.entry)
        try manager.add(.transaction(lunch))
        #expect(try manager.remove(.transaction(lunch)))
        #expect(JournalSerializer().serialize(manager.currentJournal) == text)
    }

    @Test
    func `the manager removes an entry with its comments and adds them back`() throws {
        let text = "; the entry's\n" + Self.entry
        let store = try InMemoryLedgerStore(ledger: Ledger(journal: JournalParser().parse(text)))
        let manager = try LedgerManager(store: store)
        let lunch = try #require(manager.currentJournal.transactions.first)
        #expect(try manager.remove(.transaction(lunch)))
        #expect(manager.currentJournal.items.isEmpty)
        try manager.add(.transaction(lunch))
        #expect(JournalSerializer().serialize(manager.currentJournal) == text)
    }
}
