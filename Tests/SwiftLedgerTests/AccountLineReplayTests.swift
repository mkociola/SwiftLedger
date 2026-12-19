import Foundation
@testable import SwiftLedger
import Testing

/// An `account` line nobody changed is written back from its own source line,
/// as an untouched entry is, so a save keeps its spacing (issue #151). One
/// built in code is written `account NAME  ; COMMENT`, as it always was.
@Suite("account lines written back as read") struct AccountLineReplayTests {
    @Test(arguments: [
        "account Assets:Bank:Checking    ; alias: checking",
        "account Assets:Cash\t; petty cash",
        "account Assets:Cash  ;no space after the marker",
        "account   Assets:Cash",
        "account\tAssets:Cash  ; a tab after the keyword",
        "account Assets:Cash   ",
    ])
    func `an untouched account line goes back byte for byte`(line: String) throws {
        let text = line + "\n\n2024-01-01 Lunch\n    Expenses:Food  $5\n    Assets:Cash\n"
        #expect(try JournalSerializer().serialize(JournalParser().parse(text)) == text)
    }

    /// The line is no part of the value: a parsed directive equals the one a
    /// caller builds with the same fields, hashes the same, and encodes the
    /// same, so `Journal.remove(_:)` finds it either way.
    @Test
    func `the source line takes no part in equality or encoding`() throws {
        var journal = try JournalParser().parse("account Assets:Cash    ; petty cash")
        let parsed = try #require(journal.accountDirectives.first)
        let built = try AccountDirective(name: "Assets:Cash", comment: "petty cash")
        #expect(parsed.sourceText == "account Assets:Cash    ; petty cash")
        #expect(parsed == built)
        #expect(parsed.hashValue == built.hashValue)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(parsed) == encoder.encode(built))
        let done1 = journal.remove(.accountDirective(built))
        #expect(done1)
    }

    /// Removed by name and handed back as an undo, the directive is the line
    /// the file wrote; a directive built in code is formatted afresh.
    @Test
    func `a removed directive appended again is its own line`() throws {
        var journal = try JournalParser().parse("account Assets:Cash    ; petty cash")
        let taken = journal.removeAccountDirective(named: "Assets:Cash")
        let removed = try #require(taken)
        journal.append(.accountDirective(removed))
        try journal.append(.accountDirective(AccountDirective(name: "Assets:Bank", comment: "main")))
        #expect(JournalSerializer().serialize(journal)
            == "account Assets:Cash    ; petty cash\naccount Assets:Bank  ; main")
    }
}
