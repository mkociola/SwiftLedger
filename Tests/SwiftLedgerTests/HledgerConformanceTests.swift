import Foundation
@testable import SwiftLedger
import Testing

/// hledger is the reference SwiftLedger reads a journal against.
///
/// Every `NAME.journal` under `Conformance/` was run through hledger by
/// `Scripts/hledger-fixtures.sh`, and what hledger made of it sits beside it.
/// `NAME.print.json` holds every transaction hledger read, as `print --lots
/// -x` shows it: elided amounts filled in, costs inferred, a posting that
/// took from several lots split per lot and gains generated.
/// `NAME.balance.json` holds its flat balance report, and `NAME.lots.json`
/// the same report with lot subaccounts shown, where that differs.
/// `NAME.error.txt` means hledger refused the file even with assertions and
/// lots ignored, so the parser has to refuse it too. `NAME.check.txt` means
/// hledger reads the file that way and one of its checks fails, a balance
/// assertion, an `assert` rule or a lot check, so SwiftLedger has to load the
/// file and report a failure from `checkBalanceAssertions()`,
/// `checkAssertRules(today:)` or `checkLots()`. A file hledger loads has to
/// report none. The tests never run hledger; they read the fixtures, read
/// the same journal with `JournalParser.parse(fileAt:)`, following its
/// `include` lines as hledger does, and compare what `Ledger` makes of it,
/// values and never text.
///
/// A journal SwiftLedger is known to read differently is listed in
/// `knownDivergences`. Its test then passes only while the divergence is
/// still there, so fixing one means taking its name off the list, and the
/// list is the current distance to hledger, in the repository, kept honest
/// by the suite.
@Suite("hledger conformance") struct HledgerConformanceTests {
    /// Journals SwiftLedger does not yet read the way hledger does.
    static let knownDivergences: Set<String> = [
        // hledger 2.0 reads `= 4 ABC @ $70` on a lot parent as one posting
        // of two amounts, and its lot tracking then takes the cash posting,
        // `$-280` and `10 ABC`, for a disposal of dollar lots, which looks
        // like a defect of hledger's and is not reproduced (issue #151).
        "lot-assign-with-cost",
        // hledger 2.0 fills the elided `assets:a` as one posting of `-10 ABC`
        // and `$5`, and its lot tracking keeps the disposal's `-10 ABC`
        // alone. SwiftLedger reads the line as two postings and keeps the
        // `$5` in the account until it reads such a line as hledger does.
        "lot-gain-beside-elided-disposal",
    ]

    /// The corpus, read from the repository rather than bundled, so that
    /// adding a journal and running the script is enough to test it. A file
    /// starting with `_` is a part another journal includes, not a case.
    static var journals: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.directory.path)) ?? []
        return names
            .filter { $0.hasSuffix(".journal") && !$0.hasPrefix("_") }
            .map { String($0.dropLast(".journal".count)) }
            .sorted()
    }

    private static var directory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SwiftLedgerTests
            .appending(path: "Conformance")
    }

    @Test(arguments: journals)
    func `reads the journal as hledger does`(name: String) throws {
        try withKnownIssue("SwiftLedger does not yet read \(name).journal as hledger does") {
            try Self.compare(name)
        } when: {
            Self.knownDivergences.contains(name)
        }
    }

    @Test
    func `the corpus is not empty`() {
        #expect(!Self.journals.isEmpty)
    }

    // MARK: - Comparison

    private static func compare(_ name: String) throws {
        let file = fixture("\(name).journal")

        if let message = text("\(name).error.txt") {
            // hledger refused the file, so SwiftLedger has to refuse it too.
            // What it refuses it for is not compared: the messages are
            // hledger's, and only the verdict is the contract.
            if let journal = try? JournalParser().parse(fileAt: file) {
                Issue.record(
                    """
                    hledger refuses \(name).journal and SwiftLedger read \(journal.transactions.count) \
                    transaction(s) from it.
                    --- hledger
                    \(message)
                    """,
                )
            }
            return
        }

        let journal = try JournalParser().parse(fileAt: file)
        let ledger = Ledger(journal: journal)
        let failures = checkFailures(ledger)
        if let message = text("\(name).check.txt") {
            expectReported(failures, as: message, name)
            return
        }
        for failure in failures {
            Issue.record("hledger loads \(name).journal and SwiftLedger reports \(failure.text)")
        }

        let decoder = JSONDecoder()
        let expectedTransactions = try decoder.decode(
            [HledgerTransaction].self, from: Data(contentsOf: fixture("\(name).print.json")),
        )
        let expectedBalances = try decoder.decode(
            [HledgerBalanceRow].self, from: Data(contentsOf: fixture("\(name).balance.json")),
        )
        let lotsFile = FileManager.default.fileExists(atPath: fixture("\(name).lots.json").path)
            ? fixture("\(name).lots.json") : fixture("\(name).balance.json")
        let expectedLots = try decoder.decode([HledgerBalanceRow].self, from: Data(contentsOf: lotsFile))

        let transactions = render(ledger.transactions(), in: ledger.journal)
        expectSame(transactions, render(expectedTransactions), "transactions of \(name).journal")
        expectSame(renderBalances(ledger), renderBalances(expectedBalances), "balances of \(name).journal")
        expectSame(renderLots(ledger), renderBalances(expectedLots), "lots of \(name).journal")
    }

    /// One failure SwiftLedger's checks report, and the lot failure it is,
    /// where it is one.
    private struct Failure {
        var text: String
        var lot: LotFailure?
    }

    /// What hledger refuses a file over, one each. The corpus writes no
    /// relative date, so the fixed day its rules are checked on changes no
    /// verdict.
    private static func checkFailures(_ ledger: Ledger) -> [Failure] {
        ledger.checkBalanceAssertions().map { Failure(text: "a failed assertion in \($0.transaction.description)") }
            + ledger.checkAssertRules(today: JournalDate(Date(timeIntervalSince1970: 1_798_200_000)))
            .map { Failure(text: $0.rule) }
            + ledger.checkLots().map { Failure(text: "a lot failure: \($0.message)", lot: $0) }
    }

    /// A file hledger loads with its checks off and refuses with them on has
    /// to load and report a failure, and the first has to be the one hledger
    /// reports, since both report lot failures in processing order: its
    /// message stands in hledger's, whose wording it follows.
    private static func expectReported(_ failures: [Failure], as message: String, _ name: String) {
        guard let first = failures.first else {
            Issue.record(
                """
                hledger's checks fail on \(name).journal and SwiftLedger reports \
                \(failures.isEmpty ? "nothing" : failures.map(\.text).joined(separator: "; ")).
                --- hledger
                \(message)
                """,
            )
            return
        }
        guard let lot = first.lot else { return }
        let flat = { (text: String) in text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        guard !flat(message).contains(flat(lot.message)) else { return }
        Issue.record(
            """
            hledger's checks fail on \(name).journal for another reason than SwiftLedger's first, \(lot.message)
            --- hledger
            \(message)
            """,
        )
    }

    private static func fixture(_ file: String) -> URL {
        directory.appending(path: file)
    }

    private static func text(_ file: String) -> String? {
        try? String(contentsOf: fixture(file), encoding: .utf8)
    }

    /// Records one issue showing both readings in full, so a failure reads as
    /// a diff rather than as two multi-line strings squeezed into an
    /// expression.
    private static func expectSame(_ actual: [String], _ expected: [String], _ what: String) {
        guard actual != expected else { return }
        Issue.record(
            """
            \(what) differ from hledger's reading.
            --- hledger
            \(expected.joined(separator: "\n"))
            --- SwiftLedger
            \(actual.joined(separator: "\n"))
            """,
        )
    }
}
