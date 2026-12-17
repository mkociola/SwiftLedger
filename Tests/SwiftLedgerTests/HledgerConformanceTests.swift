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
/// refuses over a balance assertion, an `assert` rule or a lot name loads
/// here, so what `checkBalanceAssertions()`, `checkAssertRules(today:)` or
/// `checkLotNames()` reports counts as the refusal, and a file hledger loads
/// has to report none. The tests never
/// run hledger; they read the fixtures, read the same journal with
/// `JournalParser.parse(fileAt:)`, following its `include` lines as hledger
/// does, and compare values, never text.
///
/// A journal SwiftLedger is known to read differently is listed in
/// `knownDivergences`. Its test then passes only while the divergence is
/// still there, so fixing one means taking its name off the list, and the
/// list is the current distance to hledger, in the repository, kept honest
/// by the suite.
@Suite("hledger conformance") struct HledgerConformanceTests {
    /// Journals SwiftLedger does not yet read the way hledger does.
    static let knownDivergences: Set<String> = []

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

        // A `check.txt` fixture is hledger refusing the file over a check
        // alone, which this harness takes as it takes any other refusal.
        let refusal = ["error.txt", "check.txt"].lazy.compactMap {
            try? String(contentsOf: fixture("\(name).\($0)"), encoding: .utf8)
        }.first
        if let message = refusal {
            // hledger refused the file, so SwiftLedger has to refuse it too.
            // What it refuses it for is not compared: the messages are
            // hledger's, and only the verdict is the contract.
            let journal = try? JournalParser().parse(fileAt: file)
            if let journal, Self.checkFailures(Ledger(journal: journal)).isEmpty {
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
        for failure in Self.checkFailures(Ledger(journal: journal)) {
            Issue.record("hledger loads \(name).journal and SwiftLedger reports \(failure)")
        }
        let decoder = JSONDecoder()
        let expectedTransactions = try decoder.decode(
            [HledgerTransaction].self, from: Data(contentsOf: fixture("\(name).print.json")),
        )
        let expectedBalances = try decoder.decode(
            [HledgerBalanceRow].self, from: Data(contentsOf: fixture("\(name).balance.json")),
        )

        expectSame(
            Self.render(journal.transactions, lots: LotContext(journal: journal)),
            Self.render(expectedTransactions),
            "transactions of \(name).journal",
        )
        expectSame(
            Self.renderBalances(Ledger(journal: journal)),
            Self.renderBalances(expectedBalances),
            "balances of \(name).journal",
        )
    }

    /// What hledger refuses a file over, one line each. The corpus writes no
    /// relative date, so the fixed day its rules are checked on changes no
    /// verdict.
    private static func checkFailures(_ ledger: Ledger) -> [String] {
        ledger.checkBalanceAssertions().map { "a failed assertion in \($0.transaction.description): \($0.actual)" }
            + ledger.checkAssertRules(today: JournalDate(Date(timeIntervalSince1970: 1_798_200_000))).map(\.rule)
            + ledger.checkLotNames().map { "a lot name in \($0.transaction.postings[$0.postingIndex].accountName)" }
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
    private static func render(_ transactions: [Transaction], lots: LotContext) -> [String] {
        let sorted = transactions.enumerated().sorted { lhs, rhs in
            lhs.element.date != rhs.element.date
                ? lhs.element.date < rhs.element.date
                : lhs.offset < rhs.offset
        }
        return sorted.flatMap { render($0.element, lots: lots) }
    }

    /// A posting that adds to a lot and writes no cost balances at the lot's,
    /// which hledger records as the posting's cost, so it is rendered so.
    private static func render(_ transaction: Transaction, lots: LotContext) -> [String] {
        var header = transaction.date.description
        if let auxDate = transaction.auxDate { header += "=\(auxDate)" }
        if let mark = marker(transaction.status) { header += " \(mark)" }
        if let code = transaction.code, !code.isEmpty { header += " (\(code))" }
        header += " \(transaction.description)"
        let inferred = inferredCosts(of: transaction.postings)
        var lots = lots
        let priced = lots.balancing(transaction.postings)
        return [header] + transaction.postings.enumerated().map { index, posting in
            // hledger records the cost a `{{…}}` lot balances at per unit.
            var lotPrice = priced[index].price
            if posting.price == nil, case let .total(total) = lotPrice, posting.amount.quantity != 0 {
                lotPrice = .perUnit(total * (1 / abs(posting.amount.quantity)))
            }
            return render(posting, inferred: inferred[index] ?? lotPrice)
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
        // A total cost is rendered as what it costs, signed: hledger stores
        // the sign written on the total times the sign of the quantity, so
        // `100 EUR @@ -110 USD` holds -110 and `-100 EUR @@ -110 USD` holds
        // 110, which is what `cost(of:)` weighs it at.
        let price = posting.price ?? inferred
        switch price {
        case let .perUnit(price): line += " @ " + render(price)
        case .total: line += " @@ " + render(price?.cost(of: posting.amount.quantity) ?? posting.amount)
        case nil: break
        }
        if let basis = posting.costBasis {
            // hledger holds the cost the lot was bought at, which is the
            // price where one is written or inferred in the lot's own
            // commodity. A posting taking from a lot holds the lot's cost,
            // whatever it sold for.
            let unit: Amount? = switch price {
            case let .perUnit(amount): amount
            case let .total(amount): amount * (1 / abs(posting.amount.quantity))
            case nil: nil
            }
            let isOwn = basis.cost == nil || unit?.commodity == basis.cost?.commodity
            let cost = posting.amount.quantity < 0 || !isOwn ? basis.cost ?? unit : unit ?? basis.cost
            line += renderBasis(basis.date?.description, basis.label, cost)
        }
        // hledger checks the assertion of a posting to a lot subaccount on
        // the lot, and books the posting under the parent without it.
        let isInLot = posting.writtenAccountName.map { Transaction.lotSubaccount(of: $0) != nil } ?? false
        if let assertion = posting.balanceAssertion, !isInLot {
            line += " \(posting.balanceAssertionOperator.rawValue) " + render(assertion)
        }
        return line + renderDates(posting.date?.description, posting.date2?.description)
    }

    /// A lot, in the form both readings are rendered to.
    private static func renderBasis(_ date: String?, _ label: String?, _ cost: Amount?) -> String {
        " {\(date ?? "-"), \(label.map { "\"\($0)\"" } ?? "-"), \(cost.map(render) ?? "-")}"
    }

    private static func render(_ amount: Amount) -> String {
        render(amount.quantity, amount.commodity)
    }

    /// A quantity at no more than the ten decimal places hledger's JSON
    /// writes, rounded half to even as it rounds them. A repeating decimal,
    /// which hledger keeps to 255 places and `Decimal` to 38, is then
    /// compared by what the fixture holds of it, and every other number as
    /// it is.
    private static func render(_ quantity: Decimal, _ commodity: String) -> String {
        var (value, rounded) = (quantity, Decimal())
        NSDecimalRound(&rounded, &value, 10, .bankers)
        return "\(rounded) \(commodity)"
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
                line += (cost.total ? " @@ " : " @ ") + render(cost.quantity, cost.commodity)
            }
            if let basis = amount.basis {
                let cost = basis.quantity.map { Amount(quantity: $0, commodity: basis.commodity ?? "") }
                line += renderBasis(basis.date, basis.label, cost)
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
