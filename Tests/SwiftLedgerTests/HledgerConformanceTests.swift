import Foundation
@testable import SwiftLedger
import Testing

/// hledger is the reference SwiftLedger reads a journal against.
///
/// Every `NAME.journal` under `Conformance/` was run through hledger by
/// `Scripts/hledger-fixtures.sh`, and what hledger made of it sits beside it:
/// `NAME.print.json` holds every transaction hledger read, with elided amounts
/// filled in and costs inferred, `NAME.balance.json` holds its flat balance
/// report, and `NAME.error.txt` means hledger refused the file. A file hledger
/// refuses over a balance assertion loads here, so a failure
/// `Ledger.checkBalanceAssertions()` reports counts as the refusal, and a file
/// hledger loads has to report none. The tests never run hledger; they read the
/// fixtures, read the same journal with `JournalParser.parse(fileAt:)`,
/// following its `include` lines as hledger does, and compare values, never
/// text.
///
/// A journal SwiftLedger is known to read differently is listed in
/// `knownDivergences`. Its test then passes only while the divergence is
/// still there, so fixing one means taking its name off the list, and the
/// list is the current distance to hledger, in the repository, kept honest
/// by the suite.
@Suite("hledger conformance") struct HledgerConformanceTests {
    /// Journals SwiftLedger does not yet read the way hledger does.
    ///
    /// `account-directive-stray-cr` is there by choice rather than by delay:
    /// hledger folds a `\r` stranded inside an `account` line into a space,
    /// where SwiftLedger refuses the file by the rule it applies to a
    /// transaction's fields, since the name is one no journal can write back.
    /// `amount-stray-cr` is the same choice made for a `\r` stranded behind a
    /// posting's amount: only the `\r` that ends a line is a line ending.
    /// `elided-virtual-commodity` is a gap: hledger reads an elided
    /// parenthesised posting as a zero in no commodity, where SwiftLedger
    /// gives it the entry's first commodity (`zeroAmount(matching:)`).
    /// `apply-account-nested`, `balance-assignment-operators` and the
    /// `decimal-mark-` and `directive-assert-` journals are what hledger 2.0
    /// changed and SwiftLedger still reads as hledger 1 did (issue #151).
    static let knownDivergences: Set<String> = [
        "account-directive-stray-cr",
        "amount-stray-cr",
        "apply-account-nested",
        "balance-assignment-operators",
        "decimal-mark-leading-mark",
        "decimal-mark-trailing-mark",
        "directive-assert-ledger",
        "elided-virtual-commodity",
        "posting-status-tabs",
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

        if let message = try? String(contentsOf: fixture("\(name).error.txt"), encoding: .utf8) {
            // hledger refused the file, so SwiftLedger has to refuse it too.
            // What it refuses it for is not compared: the messages are
            // hledger's, and only the verdict is the contract.
            let journal = try? JournalParser().parse(fileAt: file)
            if let journal, Ledger(journal: journal).checkBalanceAssertions().isEmpty {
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
        for failure in Ledger(journal: journal).checkBalanceAssertions() {
            let failed = "\(failure.transaction.description): \(failure.asserted) asserted, \(failure.actual) actual"
            Issue.record("hledger loads \(name).journal and SwiftLedger reports a failed assertion in \(failed)")
        }
        let decoder = JSONDecoder()
        let expectedTransactions = try decoder.decode(
            [HledgerTransaction].self, from: Data(contentsOf: fixture("\(name).print.json")),
        )
        let expectedBalances = try decoder.decode(
            [HledgerBalanceRow].self, from: Data(contentsOf: fixture("\(name).balance.json")),
        )

        expectSame(
            Self.render(journal.transactions),
            Self.render(expectedTransactions),
            "transactions of \(name).journal",
        )
        expectSame(
            Self.renderBalances(Ledger(journal: journal)),
            Self.renderBalances(expectedBalances),
            "balances of \(name).journal",
        )
    }

    private static func fixture(_ file: String) -> URL {
        directory.appending(path: file)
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

    // MARK: - Rendering SwiftLedger's reading

    /// One line per transaction and one per posting amount, in the form both
    /// readings are rendered to. hledger prints transactions in date order
    /// and keeps document order within a day, so SwiftLedger's are sorted the
    /// same way before rendering.
    private static func render(_ transactions: [Transaction]) -> [String] {
        let sorted = transactions.enumerated().sorted { lhs, rhs in
            lhs.element.date != rhs.element.date
                ? lhs.element.date < rhs.element.date
                : lhs.offset < rhs.offset
        }
        return sorted.flatMap { render($0.element) }
    }

    private static func render(_ transaction: Transaction) -> [String] {
        var header = transaction.date.description
        if let auxDate = transaction.auxDate { header += "=\(auxDate)" }
        if let mark = marker(transaction.status) { header += " \(mark)" }
        if let code = transaction.code, !code.isEmpty { header += " (\(code))" }
        header += " \(transaction.description)"
        let inferred = inferredCosts(of: transaction.postings)
        return [header] + transaction.postings.enumerated().map { index, posting in
            render(posting, inferred: inferred[index])
        }
    }

    /// The cost hledger infers for an exchange, by posting index. SwiftLedger
    /// stores none: it reports the exchange as a verdict. hledger hangs the
    /// cost on the unpriced postings in the first commodity, a total when
    /// that commodity is on one posting and a per-unit rate when it is on
    /// several, priced ones counted, so the verdict is rendered the same way
    /// and the two readings compared whole.
    private static func inferredCosts(of postings: [Posting]) -> [Int: PostingPrice] {
        let verdicts = Transaction.balance(of: postings)
        var costs: [Int: PostingPrice] = [:]
        for (kind, verdict) in [(Posting.Kind.real, verdicts.real), (.balancedVirtual, verdicts.bracketed)] {
            guard case let .exchange(from, target) = verdict else { continue }
            let inFrom = postings.indices.filter {
                postings[$0].kind == kind && postings[$0].amount.commodity == from.commodity
            }
            let quantity = inFrom.count == 1 ? abs(target.quantity) : abs(target.quantity / from.quantity)
            let cost = Amount(
                quantity: quantity, commodity: target.commodity, commodityIsPrefix: target.commodityIsPrefix,
            )
            for index in inFrom where postings[index].price == nil {
                costs[index] = inFrom.count == 1 ? .total(cost) : .perUnit(cost)
            }
        }
        return costs
    }

    private static func render(_ posting: Posting, inferred: PostingPrice? = nil) -> String {
        var line = "    "
        if let mark = marker(posting.status ?? .unmarked) { line += "\(mark) " }
        line += posting.delimitedAccountName
        line += "  " + render(posting.amount)
        // A total cost is rendered unsigned on both sides: hledger stores it
        // with the sign of the quantity and prints it without, and which sign
        // a store carries is representation, not reading.
        switch posting.price ?? inferred {
        case let .perUnit(price): line += " @ " + render(price)
        case let .total(price): line += " @@ " + render(abs(price.quantity), price.commodity)
        case nil: break
        }
        if let assertion = posting.balanceAssertion {
            line += " \(posting.balanceAssertionOperator.rawValue) " + render(assertion)
        }
        return line + renderDates(posting.date?.description, posting.date2?.description)
    }

    private static func render(_ amount: Amount) -> String {
        render(amount.quantity, amount.commodity)
    }

    private static func render(_ quantity: Decimal, _ commodity: String) -> String {
        "\(quantity) \(commodity)"
    }

    /// A posting's own dates, in the form both readings are rendered to.
    private static func renderDates(_ date: String?, _ date2: String?) -> String {
        let tags = [date.map { "date:\($0)" }, date2.map { "date2:\($0)" }].compactMap(\.self)
        return tags.isEmpty ? "" : "  ; " + tags.joined(separator: ", ")
    }

    private static func marker(_ status: ClearingStatus) -> String? {
        switch status {
        case .unmarked: nil
        case .pending: "!"
        case .cleared: "*"
        }
    }

    /// Every account with a non-zero balance, as `hledger balance --flat -N`
    /// lists them: postings' own accounts only, zero rows dropped.
    private static func renderBalances(_ ledger: Ledger) -> [String] {
        ledger.accounts.flatMap { account in
            ledger.balance(for: account.name)
                .filter { !$0.isZero }
                .map { "\(account.name)  \(render($0))" }
        }.sorted()
    }

    // MARK: - Rendering hledger's reading

    private static func render(_ transactions: [HledgerTransaction]) -> [String] {
        transactions.flatMap { transaction in
            var header = transaction.date
            if let date2 = transaction.date2 { header += "=\(date2)" }
            if let mark = marker(transaction.status) { header += " \(mark)" }
            if !transaction.code.isEmpty { header += " (\(transaction.code))" }
            header += " \(transaction.description)"
            return [header] + transaction.postings.flatMap(render)
        }
    }

    /// One line per amount of the posting. hledger holds a posting that moves
    /// two commodities as one posting with two amounts, and SwiftLedger as
    /// two postings; the one assertion goes on the last line, where hledger
    /// prints it and where the parser puts it. A posting with no amount at
    /// all is one that moved nothing, which hledger prints as a bare `0`
    /// and the parser reads as a zero in no commodity.
    private static func render(_ posting: HledgerPosting) -> [String] {
        let nothing = HledgerAmount(commodity: "", mantissa: 0, places: 0)
        let amounts = posting.amounts.isEmpty ? [nothing] : posting.amounts
        return amounts.enumerated().map { index, amount in
            var line = "    "
            if let mark = marker(posting.status) { line += "\(mark) " }
            line += posting.delimitedAccount
            line += "  " + render(amount.quantity, amount.commodity)
            if let cost = amount.cost {
                line += cost.total
                    ? " @@ " + render(abs(cost.quantity), cost.commodity)
                    : " @ " + render(cost.quantity, cost.commodity)
            }
            if let assertion = posting.assertion, index == amounts.count - 1 {
                let written = (assertion.total ? "==" : "=") + (assertion.inclusive ? "*" : "")
                line += " \(written) " + render(assertion.quantity, assertion.commodity)
            }
            return line + renderDates(posting.date, posting.date2)
        }
    }

    private static func renderBalances(_ rows: [HledgerBalanceRow]) -> [String] {
        rows.flatMap { row in
            // hledger keeps amounts of one commodity apart when they carry
            // different costs. That is how it stores a balance, not a
            // different balance, so they are summed before the comparison.
            var order: [String] = []
            var totals: [String: Decimal] = [:]
            for amount in row.amounts {
                if totals[amount.commodity] == nil { order.append(amount.commodity) }
                totals[amount.commodity, default: .zero] += amount.quantity
            }
            return order.compactMap { commodity -> String? in
                guard let total = totals[commodity], total != .zero else { return nil }
                return "\(row.account)  \(render(total, commodity))"
            }
        }.sorted()
    }

    private static func marker(_ status: String) -> String? {
        switch status {
        case "Pending": "!"
        case "Cleared": "*"
        default: nil
        }
    }
}

// MARK: - The fixture format

/// The projection of hledger's `print -O json` that the script writes.
private struct HledgerTransaction: Decodable {
    var date: String
    var date2: String?
    var status: String
    var code: String
    var description: String
    var postings: [HledgerPosting]
}

private struct HledgerPosting: Decodable {
    var account: String
    var kind: String
    var status: String
    var date: String?
    var date2: String?
    var amounts: [HledgerAmount]
    var assertion: HledgerAssertion?

    var delimitedAccount: String {
        switch kind {
        case "VirtualPosting": "(\(account))"
        case "BalancedVirtualPosting": "[\(account)]"
        default: account
        }
    }
}

private struct HledgerAmount: Decodable {
    var commodity: String
    var mantissa: Int
    var places: Int
    var cost: HledgerCost?

    var quantity: Decimal {
        decimal(mantissa, places)
    }
}

private struct HledgerCost: Decodable {
    var total: Bool
    var commodity: String
    var mantissa: Int
    var places: Int

    var quantity: Decimal {
        decimal(mantissa, places)
    }
}

private struct HledgerAssertion: Decodable {
    var commodity: String
    var mantissa: Int
    var places: Int
    var total: Bool
    var inclusive: Bool

    var quantity: Decimal {
        decimal(mantissa, places)
    }
}

/// One row of `balance --flat -N -O json`.
private struct HledgerBalanceRow: Decodable {
    var account: String
    var amounts: [HledgerAmount]
}

/// hledger's exact decimal: an integer mantissa and the number of places
/// after the point, which is what keeps the comparison free of rounding.
private func decimal(_ mantissa: Int, _ places: Int) -> Decimal {
    Decimal(sign: mantissa < 0 ? .minus : .plus, exponent: -places, significand: Decimal(abs(mantissa)))
}
