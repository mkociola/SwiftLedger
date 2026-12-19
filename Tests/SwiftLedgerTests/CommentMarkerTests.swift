@testable import SwiftLedger
import Testing

/// The markers that open a full-line comment, as hledger 2.0 reads them:
/// `;`, `#` and `*` between entries, at the margin or indented, and `;` alone
/// inside an entry. ledger's `%` and `|` are refused, and inside an entry a
/// line opening with one of them, or with `#`, is a posting.
@Suite("comment markers") struct CommentMarkerTests {
    @Test
    func `hash and star lines are comments, at the margin and indented`() throws {
        let text = """
        # a note
        * an org heading
          # indented
          * indented too
        2024-01-02 real
            a  $1
            b  $-1
        """
        let journal = try JournalParser().parse(text)
        #expect(Array(journal.items.prefix(4)) == [
            .comment("# a note"), .comment("* an org heading"), .comment("  # indented"), .comment("  * indented too"),
        ])
        #expect(journal.directives.isEmpty)
        #expect(JournalSerializer().serialize(journal) == text)
    }

    /// ledger reads `%` and `|` lines as comments, and hledger 2.0 refuses a
    /// file holding one, at the margin or indented, so the parser does too.
    @Test(arguments: ["% a note", "| a note", "  % a note", "  | a note"])
    func `percent and pipe lines are refused, as hledger 2.0 refuses them`(line: String) throws {
        let text = "\(line)\n2024-01-02 real\n    a  $1\n    b  $-1\n"
        #expect(throws: LedgerError.self) { try JournalParser().parse(text) }
    }

    /// Inside an entry only `;` marks a comment line, as hledger 2.0 reads
    /// it: an indented `#`, `%` or `|` line is a posting on an account of
    /// that name, and here the elided one takes nothing (issue #143).
    @Test(arguments: ["# a note", "% a note", "| a note"])
    func `a hash, percent or pipe line inside an entry is a posting`(line: String) throws {
        let text = "2026-03-01 Rent\n    Assets:Checking  -1200.00 EUR\n    Expenses:Rent  1200.00 EUR\n    \(line)"
        let transaction = try #require(try JournalParser().parse(text).transactions.first)
        #expect(transaction.postings.map(\.accountName) == ["Assets:Checking", "Expenses:Rent", line])
        #expect(transaction.postings.flatMap(\.trailingComments).isEmpty)
    }
}
