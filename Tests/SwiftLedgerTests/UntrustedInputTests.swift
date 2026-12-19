import Foundation
@testable import SwiftLedger
import Testing

/// A journal, a rules file and CSV data are files anyone may have written,
/// so no line of one may stop the process or keep it busy for good. Each
/// input here did one or the other: it ran the stack out through a function
/// calling itself for every character, passed the largest `Int`, or was
/// read again from every character of itself.
@Suite("input written to break the reader") struct UntrustedInputTests {
    static func repeated(_ text: String, _ count: Int) -> String {
        String(repeating: text, count: count)
    }

    // MARK: - CSV dates

    @Test(arguments: [("%Y", "-9223372036854775807"), ("%C", "92233720368547759"), ("%-y", "9223372036854775807")])
    func `a year past the largest Int is no date`(format: String, field: String) {
        #expect(throws: LedgerError.self) { try CSVDate.read(field, format: format, timeZone: nil) }
    }

    @Test
    func `a negative year is split into its century as a positive one is`() throws {
        var deadEnds: Set<CSVDate.DeadEnd> = []
        let read = try #require(CSVDate().parses("%Y", "-1999", limit: 2, deadEnds: &deadEnds).first)
        #expect(read.century == -20)
        #expect(read.yearOfCentury == 1)
    }

    @Test
    func `seconds from before the year 1 are no date`() throws {
        #expect(throws: LedgerError.self) { try CSVDate.read("-70000000000", format: "%s", timeZone: nil) }
        #expect(throws: LedgerError.self) { try CSVDate.read("9223372036854775807", format: "%s", timeZone: nil) }
        #expect(try CSVDate.read("86400", format: "%s", timeZone: nil) == JournalDate(year: 1970, month: 1, day: 2))
    }

    @Test(.timeLimit(.minutes(1)))
    func `a field that fails its format is refused without trying every split of its digits`() {
        let format = Self.repeated("%Y", 10) + "!"
        #expect(throws: LedgerError.self) {
            try CSVDate.read(Self.repeated("1", 60), format: format, timeZone: nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `a format of a hundred thousand characters is read`() throws {
        let dashes = Self.repeated("-", 100_000)
        let date = try CSVDate.read("2024" + dashes, format: "%Y" + dashes, timeZone: nil)
        #expect(try date == JournalDate(year: 2024, month: 1, day: 1))
        #expect(throws: LedgerError.self) {
            try CSVDate.read(Self.repeated("1", 1000), format: Self.repeated("%-d", 1000), timeZone: nil)
        }
    }

    // MARK: - CSV rules

    @Test(.timeLimit(.minutes(1)))
    func `a field that names itself twice in every assignment is worked out once for each`() throws {
        let doubling = Self.repeated("comment %{comment}%{comment}\n", 60)
        let files = try CSVIncludeTests.files(["bank.csv.rules": CSVIncludeTests.rules + doubling])
        defer { files.remove() }
        #expect(try CSVIncludeTests.bakery(in: files.parse("top.journal")).comment == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a value doubled past a million characters is refused`() throws {
        let doubling = "comment x\n" + Self.repeated("comment %{comment}%{comment}\n", 60)
        let files = try CSVIncludeTests.files(["bank.csv.rules": CSVIncludeTests.rules + doubling])
        defer { files.remove() }
        #expect(throws: LedgerError.self) { try files.parse("top.journal") }
    }

    @Test
    func `function calls nested past a hundred are refused`() throws {
        let nested = { (depth: Int) in "%{" + Self.repeated("upper(", depth) + "%1" + Self.repeated(")", depth) + "}" }
        #expect(throws: Never.self) { try CSVTemplate(nested(100), line: 1) }
        #expect(throws: LedgerError.self) { try CSVTemplate(nested(101), line: 1) }
        #expect(throws: LedgerError.self) { try CSVTemplate(nested(20000), line: 1) }
    }

    @Test(.timeLimit(.minutes(1)))
    func `an amount field of nothing but signs is read in a loop`() {
        #expect(CSVSign.reads(Self.repeated("+", 200_000) + "5"))
        #expect(CSVSign.reads(Self.repeated("(", 100_000) + "5" + Self.repeated(")", 100_000)))
        #expect(CSVSign.reads("((5))") && CSVSign.reads("(-(5))") && CSVSign.reads("-(5)") && CSVSign.reads("---5"))
        #expect(!CSVSign.reads("--(5)") && !CSVSign.reads("----5") && !CSVSign.reads("- -5"))
        #expect(CSVSign.reads("(--5)") && CSVSign.reads("-(-(+ 5))") && CSVSign.reads("(-(--(5)))"))
    }

    @Test(.timeLimit(.minutes(1)))
    func `a whole number in a hundred thousand parentheses is read in a loop`() {
        let open = Self.repeated("( ", 100_000)
        #expect(Int(wholeNumber: open + "- 0x1f" + Self.repeated(" )", 100_000)) == -31)
        #expect(Int(wholeNumber: open + "1") == nil)
        #expect(Int(wholeNumber: "(") == nil)
        #expect(Int(wholeNumber: "()") == nil)
    }

    // MARK: - Queries and assert rules

    @Test
    func `a query nested past fifty levels is refused`() throws {
        let parentheses = { (depth: Int) in
            "expr:'" + Self.repeated("(", depth) + "x" + Self.repeated(")", depth) + "'"
        }
        #expect(throws: Never.self) { try Query(parsing: Self.repeated("not:", 50) + "x") }
        #expect(throws: Never.self) { try Query(parsing: parentheses(50)) }
        #expect(throws: QueryError.self) { try Query(parsing: Self.repeated("not:", 51) + "x") }
        #expect(throws: QueryError.self) { try Query(parsing: parentheses(51)) }
        #expect(throws: LedgerError.self) {
            try JournalParser().parse("assert none  " + Self.repeated("not:", 20000) + "x\n")
        }
        #expect(throws: LedgerError.self) { try JournalParser().parse("assert none  " + parentheses(20000) + "\n") }
    }

    static let entries = "2026-01-05 x\n    a  1\n    b\n\n2026-02-05 y\n    a  1\n    b\n\n"

    /// hledger 2.0 passes each of these rules.
    @Test(.timeLimit(.minutes(1)), arguments: [
        "every 9223372036854775807th monday", "every 0th monday", "every tue from 99999999999999999",
        "every 2nd day of week from 99999999999999999999",
    ])
    func `a rule on a day or a year past any calendar is checked`(period: String) throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.entries + "assert none \(period)  acct:nomatch\n"))
        #expect(try ledger.checkAssertRules(today: JournalDate(year: 2026, month: 12, day: 18)).isEmpty)
    }

    @Test
    func `the day of the week is the calendar's, in any year`() throws {
        #expect(try JournalDate(year: 2026, month: 12, day: 18).weekday == 5)
        #expect(try JournalDate(year: 2000, month: 2, day: 29).weekday == 2)
        #expect(try JournalDate(year: 1, month: 1, day: 1).weekday == 1)
        #expect(try JournalDate(year: 99_999_999_999_999_999, month: 1, day: 1).weekday == 5)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a rule cut into more periods than a calendar of ten thousand years fails whole`() throws {
        let rule = "assert none daily from 2000 to 400000  acct:nomatch\n"
        let ledger = try Ledger(journal: JournalParser().parse(Self.entries + rule))
        let failures = try ledger.checkAssertRules(today: JournalDate(year: 2026, month: 12, day: 18))
        #expect(failures.map(\.checkpoints) == [[.init(start: nil, end: nil, rows: [])]])
    }

    // MARK: - Amount fields

    /// Fields that open tens of thousands of pieces that nothing closes, or
    /// that one mark at the far end closes.
    static let unclosed: [Field] = [
        "1 \(repeated("{", 100_000))", "1 A \(repeated("{", 100_000)) \"}", "1 A \(repeated("{", 100_000)) }",
        "1 A \(repeated("[ ", 50000))", "1 A \(repeated("( ", 50000))", "1 \(repeated("( ", 50000))x ;)",
        "1 A \(repeated("(( ", 30000)))", "1 \(repeated("1 [ ", 30000))",
    ].map(Field.init)

    /// An amount field, named in a test's output by how it opens.
    struct Field: CustomTestStringConvertible {
        let text: String
        var testDescription: String {
            String(text.prefix(12))
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: unclosed)
    func `a posting that opens pieces it never closes is read once through`(field: Field) {
        _ = try? JournalParser().parse("2024-01-01 t\n    a  \(field.text)\n    b\n")
    }

    @Test
    func `each piece closes where it did when every one was searched for afresh`() {
        let field = "1 A {\"}\" $5} {{ \"x}}\" } {{a}} {b} [d] ((1) (x ;) (2)) (y ; {"
        let scan = JournalParser.scanAmountField(field)
        let pieces = ["{\"}\" $5}", "{ \"x}}\" }", "{{a}}", "{b}", "[d]", "((1) (x ;) (2))"]
        #expect(scan.pieces.map { String(field[$0.range]) } == pieces)
        #expect(scan.comment.map { String(field[$0...]) } == "; {")
        let grouped = "1 + (2 * (3)) + (4 ; (5))"
        #expect(JournalParser.scanAmountField(grouped).comment.map { String(grouped[$0...]) } == "; (5))")
    }

    @Test(.timeLimit(.minutes(1)))
    func `a D line of five thousand characters is refused in good time`() {
        #expect(throws: LedgerError.self) { try JournalParser().parse("D $1.00 " + Self.repeated("{", 5000) + "\n") }
    }
}
