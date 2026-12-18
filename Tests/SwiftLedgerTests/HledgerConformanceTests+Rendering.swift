import Foundation
@testable import SwiftLedger

/// Both readings, SwiftLedger's and hledger's, rendered to one line per
/// transaction and one per posting amount, so that they compare whole.
extension HledgerConformanceTests {
    // MARK: - Rendering SwiftLedger's reading

    /// `transactions` as `Ledger` gives them, in date order and in document
    /// order within a day, which is the order hledger prints them in.
    /// `journal` is the one they come from, whose declarations decide what
    /// an entry holding a lot balances at, and so the cost an exchange is
    /// rendered with.
    static func render(_ transactions: [Transaction], in journal: Journal) -> [String] {
        transactions.flatMap { transaction in
            var header = transaction.date.description
            if let auxDate = transaction.auxDate { header += "=\(auxDate)" }
            if let mark = marker(transaction.status) { header += " \(mark)" }
            if let code = transaction.code, !code.isEmpty { header += " (\(code))" }
            header += " \(transaction.description)"
            let inferred = inferredCosts(of: transaction.postings, in: journal)
            return [header] + transaction.postings.enumerated().map { index, posting in
                render(posting, inferred: inferred[index])
            }
        }
    }

    /// The cost hledger infers for an exchange, by posting index. SwiftLedger
    /// stores none: it reports the exchange as a verdict. hledger hangs the
    /// cost on the unpriced postings in the first commodity, a total when
    /// that commodity is on one posting and a per-unit rate when it is on
    /// several, priced ones counted, so the verdict is rendered the same way
    /// and the two readings compared whole.
    private static func inferredCosts(of postings: [Posting], in journal: Journal) -> [Int: PostingPrice] {
        let verdicts = Transaction.balance(of: postings, in: journal)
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

    private static func render(_ posting: Posting, inferred: PostingPrice?) -> String {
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
            line += renderBasis(basis.date?.description, basis.label, basis.cost)
        }
        if let assertion = posting.balanceAssertion {
            line += " \(posting.balanceAssertionOperator.rawValue) " + render(assertion)
        }
        return line + renderTags(
            posting.lotType?.rawValue, posting.isGenerated, posting.isLotSplit,
            posting.date?.description, posting.date2?.description,
        )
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
    private static func render(_ quantity: Decimal, _ commodity: String, places: Int = 10) -> String {
        var (value, rounded) = (quantity, Decimal())
        NSDecimalRound(&rounded, &value, places, .bankers)
        return "\(rounded) \(commodity)"
    }

    /// How the lot engine read a posting and a posting's own dates, in the
    /// form both readings are rendered to.
    private static func renderTags(
        _ type: String?, _ isGenerated: Bool, _ isSplit: Bool, _ date: String?, _ date2: String?,
    ) -> String {
        let tags = [
            type.map { "ptype:\($0)" }, isGenerated ? "generated" : nil, isSplit ? "split" : nil,
            date.map { "date:\($0)" }, date2.map { "date2:\($0)" },
        ].compactMap(\.self)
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
    static func renderBalances(_ ledger: Ledger) -> [String] {
        ledger.accounts.flatMap { account in
            ledger.balance(for: account.name)
                .filter { !$0.isZero }
                .map { "\(account.name)  \(render($0))" }
        }.sorted()
    }

    /// Every lot held and every account's balance outside its lots, as
    /// `hledger balance --lots --flat -N` lists them.
    static func renderLots(_ ledger: Ledger) -> [String] {
        var inLots: [String: [String: Decimal]] = [:]
        var lines: [String] = []
        for lot in ledger.lots() {
            inLots[lot.account, default: [:]][lot.amount.commodity, default: .zero] += lot.amount.quantity
            lines.append("\(lot.account)\(renderLotName(lot.basis))  \(render(lot.amount))")
        }
        for account in ledger.accounts {
            for amount in ledger.balance(for: account.name) {
                let rest = amount.quantity - (inLots[account.name]?[amount.commodity] ?? .zero)
                if rest != .zero { lines.append("\(account.name)  \(render(rest, amount.commodity))") }
            }
        }
        return lines.sorted()
    }

    /// A lot subaccount's name, which shows the lot's cost to eight places.
    private static func renderLotName(_ basis: CostBasis) -> String {
        " {\(basis.date?.description ?? "-"), \(basis.label.map { "\"\($0)\"" } ?? "-"), "
            + "\(basis.cost.map { render($0.quantity, $0.commodity, places: 8) } ?? "-")}"
    }

    // MARK: - Rendering hledger's reading

    static func render(_ transactions: [HledgerTransaction]) -> [String] {
        transactions.flatMap { transaction in
            var header = transaction.date
            if let date2 = transaction.date2 { header += "=\(date2)" }
            if let mark = marker(transaction.status) { header += " \(mark)" }
            if !transaction.code.isEmpty { header += " (\(transaction.code))" }
            header += " \(transaction.description)"
            return [header] + movingAssertionsBack(transaction.postings).flatMap(render)
        }
    }

    /// `postings` with each assertion `print --lots` moved off a lot posting
    /// put back on it. hledger moves it to a zero posting to the parent
    /// account, made inclusive so that it still sees the lot, where
    /// SwiftLedger keeps it on the posting that wrote it.
    private static func movingAssertionsBack(_ postings: [HledgerPosting]) -> [HledgerPosting] {
        var result: [HledgerPosting] = []
        for posting in postings {
            guard posting.parentAssertion == true, var last = result.popLast() else {
                result.append(posting)
                continue
            }
            last.assertion = posting.assertion
            last.assertion?.inclusive = false
            result.append(last)
        }
        return result
    }

    /// One line per amount of the posting. hledger holds a posting that moves
    /// two commodities as one posting with two amounts, and SwiftLedger as
    /// two postings; the one assertion goes on the last line, where hledger
    /// prints it and where the parser puts it. A posting with no amount at
    /// all is one that moved nothing, which hledger prints as a bare `0`
    /// and the parser reads as a zero in no commodity.
    ///
    /// `print --lots` names a lot posting's account after its lot, which
    /// SwiftLedger books under the parent with the lot on the amount, as
    /// plain `print` does, so the lot's date and label are read from the
    /// name and its cost, which the name rounds, from the amount.
    private static func render(_ posting: HledgerPosting) -> [String] {
        let nothing = HledgerAmount(commodity: "", mantissa: 0, places: 0)
        let amounts = posting.amounts.isEmpty ? [nothing] : posting.amounts
        let named = lotName(posting.account)
        let account = named.map { posting.delimitedAccount.replacingOccurrences(of: posting.account, with: $0.parent) }
            ?? posting.delimitedAccount
        return amounts.enumerated().map { index, amount in
            var line = "    "
            if let mark = marker(posting.status) { line += "\(mark) " }
            line += account
            line += "  " + render(amount.quantity, amount.commodity)
            if let cost = amount.cost {
                line += (cost.total ? " @@ " : " @ ") + render(cost.quantity, cost.commodity)
            }
            if let basis = amount.basis {
                let cost = basis.quantity.map { Amount(quantity: $0, commodity: basis.commodity ?? "") }
                line += renderBasis(
                    named?.basis.date?.description ?? basis.date, named?.basis.label ?? basis.label,
                    cost ?? named?.basis.cost,
                )
            }
            if let assertion = posting.assertion, index == amounts.count - 1 {
                let written = (assertion.total ? "==" : "=") + (assertion.inclusive ? "*" : "")
                line += " \(written) " + render(assertion.quantity, assertion.commodity)
            }
            return line + renderTags(
                posting.ptype, posting.generated ?? false, posting.split ?? false, posting.date, posting.date2,
            )
        }
    }

    /// Each row of hledger's balance report, a lot subaccount's in the form
    /// `renderLots(_:)` gives SwiftLedger's lots.
    static func renderBalances(_ rows: [HledgerBalanceRow]) -> [String] {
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
            let account = lotName(row.account).map { $0.parent + renderLotName($0.basis) }
                ?? row.account
            return order.compactMap { commodity -> String? in
                guard let total = totals[commodity], total != .zero else { return nil }
                return "\(account)  \(render(total, commodity))"
            }
        }.sorted()
    }

    /// The lot an account of hledger's names, as `Transaction.lotSubaccount`
    /// reads it, or else as hledger names a lot of an AVERAGE pool, by its
    /// date and label alone, `assets:stocks:{2026-01-10}`, since the pool
    /// sets its cost.
    private static func lotName(_ account: String) -> (parent: String, basis: CostBasis)? {
        if let named = Transaction.lotSubaccount(of: account) { return named }
        guard account.hasSuffix("}"), let open = account.range(of: ":{", options: .backwards),
              let parts = try? JournalParser.basisParts(account[open.upperBound...].dropLast(), in: account),
              let date = parts.date, parts.cost == nil else { return nil }
        return (String(account[..<open.lowerBound]), CostBasis(date: date, label: parts.label))
    }

    private static func marker(_ status: String) -> String? {
        switch status {
        case "Pending": "!"
        case "Cleared": "*"
        default: nil
        }
    }
}
