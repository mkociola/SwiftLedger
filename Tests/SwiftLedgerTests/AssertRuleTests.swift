import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0's `assert` rules: read and kept by the parser, refused where
/// hledger refuses them, and checked by `Ledger.checkAssertRules(today:)`
/// as hledger checks them (issue #152). The verdicts are pinned against
/// hledger in the `assert-rule` conformance journals; these pin what a
/// failure reports.
@Suite("assert rules") struct AssertRuleTests {
    private static let today = JournalDate(Date(timeIntervalSince1970: 1_797_508_800)) // 2026-12-17

    private static let entries = """
    2026-03-01 Opening
        assets:bank     $5
        equity

    2026-03-05 Groceries
        assets:bank    $-10
        expenses:food   $10

    2026-03-09 Lunch
        assets:bank     $-1
        expenses:food    $1

    """

    private static func failures(_ text: String, today: JournalDate = today) throws -> [AssertRuleFailure] {
        try Ledger(journal: JournalParser().parse(text)).checkAssertRules(today: today)
    }

    /// The issue's example: checked daily, the bank is below zero from the
    /// 5th on, and the skip line skips the checks from the 4th to the 7th,
    /// so the rule fails on the 8th and the 9th with the bank's row, as
    /// hledger reports it.
    @Test
    func `a failing rule reports each checkpoint it fails at and the rows that matched`() throws {
        let failures = try Self.failures("""
        assert none daily  type:A balance:<0       ; no asset account is ever negative
          skip 2026-03-04..2026-03-08              ; transfer delayed

        """ + Self.entries)
        let failure = try #require(failures.first)
        #expect(failures.count == 1)
        #expect(failure.rule.hasPrefix("assert none daily  type:A balance:<0"))
        #expect(failure.file == nil)
        #expect(failure.checkpoints.map { $0.start?.description } == ["2026-03-08", "2026-03-09"])
        #expect(failure.checkpoints.map { $0.end?.description } == ["2026-03-09", "2026-03-10"])
        let row = try #require(failure.checkpoints.last?.rows.first)
        #expect(row.account == "assets:bank")
        #expect(row.balance == [Amount(quantity: -6, commodity: "$", commodityIsPrefix: true)])
        #expect(row.change == [Amount(quantity: -1, commodity: "$", commodityIsPrefix: true)])
    }

    /// Every failing rule is reported, in the order the rules are read, a
    /// passing one left out; a `some` rule reports no rows.
    @Test
    func `every failing rule is reported in reading order`() throws {
        let failures = try Self.failures("""
        assert some  income
        assert none  expenses:nothing
        assert none  expenses:food amt:>5

        """ + Self.entries)
        #expect(failures.map(\.rule) == ["assert some  income", "assert none  expenses:food amt:>5"])
        #expect(failures.first?.checkpoints.first?.rows == [])
        #expect(failures.first?.checkpoints.first?.start == nil)
    }

    /// A relative date is read from the day the caller passes, so the same
    /// rule holds on one day and fails on another.
    @Test
    func `relative dates are read from the day passed in`() throws {
        let rule = "assert some  assets:bank date:'-7 days..'\n\n" + Self.entries
        #expect(try Self.failures(rule, today: JournalDate(year: 2026, month: 3, day: 12)).isEmpty)
        #expect(try Self.failures(rule, today: JournalDate(year: 2026, month: 4, day: 12)).count == 1)
    }

    /// A rule sees every entry of every file, and names the file it is
    /// written in.
    @Test
    func `a rule in an included file sees the whole tree and names its file`() throws {
        let files = try JournalFiles([
            "rules.journal": "assert none  expenses:food\n",
            "main.journal": "include rules.journal\n\n" + Self.entries,
        ])
        defer { files.remove() }
        let failures = try Ledger(journal: files.parse("main.journal")).checkAssertRules(today: Self.today)
        #expect(failures.map(\.file?.lastPathComponent) == ["rules.journal"])
    }

    /// A line inside a block comment is text, not a rule.
    @Test
    func `a rule inside a block comment is not checked`() throws {
        #expect(try Self.failures("comment\nassert none\nend comment\n\n" + Self.entries).isEmpty)
    }

    /// Each form hledger 2.0 refuses refuses the file at its line, and the
    /// rule and its skip lines otherwise go back as written.
    @Test(arguments: [
        ("assert true", 1), ("assert NONE", 1), ("assert none foo bar", 1), ("assert none monthly assets", 1),
        ("assert none  acct:(unclosed", 1), ("assert none  amt:x", 1), ("assert none  depth:x", 1),
        ("assert none  type:Z", 1), ("assert none  status:x", 1), ("assert none  expr:'date:2026 or desc:x'", 1),
        ("assert none  any:'bank change:>1'", 1), ("assert none\n  skip 2026-01-01", 2),
        ("assert none monthly\n  foo", 2), ("assert none monthly\n  skip monthly in 2026", 2),
        ("assert none monthly\n  skip foo", 2), ("assert none monthly\n  skip", 2),
        ("assert none monthly\n   \n  skip 2026-01", 3),
    ] as [(String, Int)])
    func `a rule hledger 2.0 refuses refuses the file at its line`(text: String, line: Int) {
        #expect { try JournalParser().parse(text + "\n") } throws: { ($0 as? LedgerError)?.line == line }
    }

    @Test
    func `a rule and its skip lines are kept as written`() throws {
        let text = "assert none monthly  expenses change:>+300  ; a note\n  ; why\n  skip 2026-02  ; holiday\n\n"
            + Self.entries
        let journal = try JournalParser().parse(text)
        #expect(JournalSerializer().serialize(journal) == text)
    }

    /// A `commodity` line's comment starts at its first `;`, one space in
    /// front of it or none, as hledger reads the line, so the tags a posting
    /// inherits from it do not depend on the spacing, a tab after the keyword
    /// included.
    @Test(arguments: [
        "commodity $ ; abroad:", "commodity $;abroad:", "commodity $  ; abroad:", "commodity\t$  ; abroad:",
    ])
    func `a commodity line's tags are read from its first semicolon`(declaration: String) throws {
        let failures = try Self.failures(declaration + "\n\nassert some  tag:abroad\n\n" + Self.entries)
        #expect(failures.isEmpty)
    }

    /// A `commodity` line inside a block comment is text, so its tags reach
    /// no posting.
    @Test
    func `a commodity line inside a block comment declares no tags`() throws {
        let failures = try Self.failures("""
        comment
        commodity $  ; abroad:
        end comment

        assert none  tag:abroad

        """ + Self.entries)
        #expect(failures.isEmpty)
    }
}
