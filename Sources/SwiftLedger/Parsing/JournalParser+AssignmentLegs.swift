// MARK: - What a balance assignment counts and posts

import Foundation

extension JournalParser {
    /// The date each posting of `entry` is dated by its comments, if any.
    /// A posting dated before the entry counts toward every assignment in
    /// it, wherever it is written, so it goes into `running` here; one dated
    /// after it toward none, though toward every later one, as hledger 2.0
    /// reads them.
    static func postingDates(
        of entry: RawEntry, countingEarlier running: inout [String: Ledger.CommoditySums],
    ) throws -> [JournalDate?] {
        let year = entry.header.date.year
        let dates = try entry.rawPostings.map { raw in
            try raw.amount.flatMap { try posting(from: raw, amount: $0).datedByComments(year: year).date }
        }
        for (raw, date) in zip(entry.rawPostings, dates) where date.map({ $0 < entry.header.date }) == true {
            if let amount = raw.amount { Ledger.accumulate(amount, into: &running[raw.measuredAccount, default: [:]]) }
        }
        return dates
    }

    /// Refuses `transaction` when it balances only as an exchange whose
    /// inferred cost would go on a leg of a balance assignment that posts
    /// several, at `legs` in it: `a == 3 EUR` on an account holding $2
    /// posts `$-2` and `3 EUR`, and no cost is inferred for them.
    ///
    /// hledger 2.0 posts those legs as one amount in several commodities,
    /// and an inferred cost goes on every posting in the commodity the
    /// exchange is from. Where one of them is the assignment's, no cost
    /// can go on it, and hledger refuses the entry as unbalanced, as this
    /// does. Inferred here, the cost would book a conversion the file never
    /// wrote. `posted` counts the postings `legs` index, which are the
    /// transaction's unless an elided line was filled in more than one.
    static func requireNoExchange(
        within legs: [[Int]], of transaction: Transaction, posted: Int, lots: LotContext,
    ) throws {
        let legs = legs.filter { $0.count > 1 }.joined()
        let verdict = Transaction.balance(of: transaction.postings, formats: nil, lots: lots).real
        guard !legs.isEmpty, posted == transaction.postings.count, case let .exchange(from, _) = verdict,
              legs.contains(where: { transaction.postings[$0].amount.commodity == from.commodity })
        else { return }
        throw LedgerError.unbalancedTransaction(commodity: from.commodity, imbalance: from.quantity)
    }

    /// Whether amounts priced `lhs` and `rhs` go back as one amount, as
    /// hledger 2.0 sums them: at the same unit price, or at any total price
    /// in the same commodity.
    static func goBack(_ lhs: PostingPrice, _ rhs: PostingPrice) -> Bool {
        guard case let .total(left) = lhs, case let .total(right) = rhs else { return lhs == rhs }
        return left.commodity == right.commodity
    }

    /// Two amounts taken back together (`goBack`), as one. A total price is
    /// the cost of the whole amount, so the costs add, each with the sign of
    /// its quantity, as hledger 2.0 adds them: `2 X @@ €10` and `3 X @@ €10`
    /// go back as `-5 X @@ €20`, `2 X @@ €10` and `-1 X @@ €10` as
    /// `-1 X @@ €0`, and `2 X @@ €10` and `3 X @@ €12` as `-5 X @@ €22`.
    static func merged(
        _ lhs: (amount: Amount, price: PostingPrice), with rhs: (amount: Amount, price: PostingPrice),
    ) -> (amount: Amount, price: PostingPrice) {
        let amount = lhs.amount + rhs.amount
        guard case .total = lhs.price else { return (amount, lhs.price) }
        let cost = lhs.price.cost(of: lhs.amount.quantity) + rhs.price.cost(of: rhs.amount.quantity)
        return (amount, .total(amount.quantity < 0 ? cost * -1 : cost))
    }
}
