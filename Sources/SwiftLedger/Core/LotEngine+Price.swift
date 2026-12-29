import Foundation

extension LotEngine {
    /// Prices the postings of `entry` that move units of a commodity tracked
    /// by lots both ways, where it pays, or is paid, for what they do not add
    /// up to, as hledger 2.0 does before it asks which of them are a
    /// transfer. Returns `false` where it refuses the entry instead, which
    /// is reported.
    ///
    /// The one posting that moves exactly the units left over is what the
    /// payment is for, at a total price, whatever its account, and the
    /// others have none: `-1 ABC`, `1 ABC` and `2 ABC` beside `$-10` move
    /// one unit and buy two. Where several move as many, a fee split off its
    /// source among them, hledger 2.0 cannot tell them apart, and shares the
    /// payment among all the postings of the commodity by the units left
    /// over, those it gives and takes alike: the entry then has no transfer
    /// left to it but by its quantities (`classify(_:in:by:fees:)`). Where
    /// none does, it takes the difference for a mistake.
    mutating func pricingTraded(_ postings: inout [Posting], of entry: Transaction, gains: [Int]) -> Bool {
        let commodities = Set(postings.map(\.amount.commodity))
            .filter { movesBothWays($0, in: postings, gains: gains) }
        guard !commodities.isEmpty, case let .exchange(first, second) = TransactionBalancing.verdicts(
            of: entry.postings, written: entry.writtenDigits, lots: context,
        ).real else { return true }
        let counted = postings.indices.filter { postings[$0].kind == .real && !gains.contains($0) }
        let moving = { [postings] (left: Amount) in
            counted.filter { index in
                postings[index].amount.commodity == left.commodity && postings[index].amount.quantity == left.quantity
            }
        }
        let mistaken = [first, second].filter { commodities.contains($0.commodity) && moving($0).isEmpty }
        guard mistaken.isEmpty else {
            fail(.mismatchedTransfer, "\(mistaken.map(\.commodity).sorted().joined(separator: ", ")) is a lot-tracked "
                + "commodity being transferred between accounts, so no balancing conversion cost was inferred; "
                + "its quantities are expected to add up.", in: entry)
            return false
        }
        // The price goes on the one of the two commodities that names a lot,
        // or else on the one declared to be in lots, or on the first.
        let isNamed = { (left: Amount) in
            entry.postings.contains { $0.costBasis != nil && $0.amount.commodity == left.commodity }
        }
        let isDeclared = { [context] (left: Amount) in context.lotCommodities.contains(left.commodity) }
        let test = isNamed(first) == isNamed(second) ? isDeclared : isNamed
        let (left, payment) = test(second) && !test(first) ? (second, first) : (first, second)
        guard commodities.contains(left.commodity) else { return true }
        let paid = payment.quantity < 0 ? payment.negated : payment
        let whole = moving(left)
        if whole.count == 1 {
            postings[whole[0]].price = .total(paid)
        } else {
            for index in counted where postings[index].amount.commodity == left.commodity {
                postings[index].price = .perUnit(paid / abs(left.quantity))
            }
        }
        return true
    }

    /// Whether the real postings of `postings`, but for its `gains`, move
    /// units of `commodity` both ways, and it is tracked by lots: declared
    /// so, or in a posting that names its lot.
    private func movesBothWays(_ commodity: String, in postings: [Posting], gains: [Int]) -> Bool {
        var (leaves, enters, isTracked) = (false, false, context.lotCommodities.contains(commodity))
        for index in postings.indices where postings[index].amount.commodity == commodity {
            guard postings[index].kind == .real, !gains.contains(index) else { continue }
            leaves = leaves || postings[index].amount.quantity < 0
            enters = enters || postings[index].amount.quantity > 0
            isTracked = isTracked || postings[index].costBasis != nil
        }
        return leaves && enters && isTracked
    }

    /// Prices those of `postings` at `indices` that have no price by what
    /// the entry pays for their commodity (`payment(for:of:in:gains:)`).
    mutating func pricePayments(
        for indices: [Int], of postings: inout [Posting], in entry: Transaction, gains: [Int],
    ) {
        let unpriced = indices.filter { postings[$0].price == nil }
        var payments: [String: PostingPrice] = [:]
        for commodity in Set(unpriced.map { postings[$0].amount.commodity }) {
            payments[commodity] = payment(for: commodity, of: postings, in: entry, gains: gains)
        }
        for index in unpriced {
            postings[index].price = payments[postings[index].amount.commodity]
        }
    }

    /// Prices the acquisitions at `indices` of `postings` that write no
    /// price: at the lot's cost where the entry pays for it, `priced` being
    /// its postings with their lot costs as prices, and by the payment where
    /// the lot has none. An entry that moves the units it acquires shows no
    /// price, as hledger 2.0 prints it.
    mutating func priceAcquisitions(
        _ indices: [Int], of postings: inout [Posting], in entry: Transaction, by priced: [Posting], gains: [Int],
    ) {
        let uncosted = indices.filter { postings[$0].costBasis?.cost == nil }
        pricePayments(for: uncosted, of: &postings, in: entry, gains: gains)
        for index in indices where postings[index].price == nil && priced[index].price != nil {
            postings[index].price = postings[index].costBasis?.cost.map { .perUnit($0) }
        }
    }

    /// What the other postings of `postings` pay for, or fetch for, the units
    /// the entry moves of `commodity`, as their price: what they add up to at
    /// cost, the gains left out, when that is in one other commodity alone,
    /// as a total. Two postings of the commodity with no cost share what is
    /// paid by their units, at a price per unit, as hledger 2.0 prices them:
    /// `9 ABC` and `1 ABC` beside `-$500` at $50 each, and a zero beside one
    /// shares it too, and takes nothing of it. Units moved both ways are
    /// priced already, where they are at all (`pricingTraded`).
    ///
    /// The postings of the commodity are looked at with the prices `entry`
    /// writes, and not the ones they were given since. A zero's own price
    /// pays nothing.
    private mutating func payment(
        for commodity: String, of postings: [Posting], in entry: Transaction, gains: [Int],
    ) -> PostingPrice? {
        guard !movesBothWays(commodity, in: postings, gains: gains) else { return nil }
        var priced = postings
        for index in priced.indices where priced[index].amount.commodity == commodity {
            priced[index].price = priced[index].amount.isZero ? nil : entry.postings[index].price
        }
        priced = context.balancing(priced)
        var sums: [String: Amount] = [:]
        var (units, sharing) = (Decimal.zero, 0)
        for index in priced.indices where !gains.contains(index) && priced[index].kind == .real {
            let cost = priced[index].atCost
            if cost.commodity == commodity {
                units += cost.quantity
                sharing += 1
            } else {
                sums[cost.commodity] = sums[cost.commodity].map { $0 + cost } ?? cost
            }
        }
        let left = sums.values.filter { !$0.isZero }
        guard left.count == 1, let sum = left.first, units != 0 else { return nil }
        let paid = units < 0 ? sum : sum.negated
        return sharing > 1 ? .perUnit(paid / abs(units)) : .total(paid)
    }

    /// Prices those of `out` that move no lot, in the commodity of an
    /// acquisition or a disposal priced by the entry's payment, as it is
    /// priced, as hledger 2.0 shares the payment with them: `0 ABC` beside a
    /// bare `10 ABC` and `$-500` is `0 ABC @ $50`, one naming a lot or
    /// writing a price of its own too, and so is `1 ABC {$3}` to an expense,
    /// bought beside `2 ABC` from equity for `$-20`, `@ $6.67` whatever its
    /// lot says. An elided line, filled later, has no price, and nor has one
    /// beside a transfer.
    func sharePrices(_ out: inout [[Posting]], of postings: [Posting], by priced: [Posting], _ moves: Moves) {
        var shared: [String: PostingPrice] = [:]
        for index in postings.indices where [.acquire, .dispose].contains(moves.types[index]) {
            let commodity = postings[index].amount.commodity
            guard shared[commodity] == nil, priced[index].price == nil,
                  case .perUnit? = postings[index].price else { continue }
            shared[commodity] = postings[index].price
        }
        for commodity in shared.keys where movesBothWays(commodity, in: postings, gains: moves.gains) {
            shared[commodity] = nil
        }
        guard !shared.isEmpty else { return }
        for index in out.indices where out[index].count == 1 {
            let other = out[index][0]
            guard let price = shared[other.amount.commodity], other.kind == .real, other.lotReading == nil,
                  other.amount.isZero || other.price == nil && !other.isElided else { continue }
            out[index][0].price = price
        }
    }

    /// Whether the disposal at `index` gives its units away in kind, which
    /// needs no price: it has none, and an account that keeps no lots, an
    /// expense, a revenue, equity or an account out of lot tracking,
    /// receives units of the same commodity. An asset that may hold lots is
    /// none, though it tracks none of a commodity no line declares lotful,
    /// and nor is a liability.
    ///
    /// One that names its lot, `{}` included, does so only where those
    /// accounts receive in all, on any kind of posting, exactly what the
    /// entry disposes of without a price. Beside a fee with a price that an
    /// elided line pays, a budget line, or units handed on, hledger 2.0
    /// wants a price for it.
    mutating func isInKind(_ index: Int, of postings: [Posting], _ moves: Moves) -> Bool {
        let posting = postings[index]
        guard posting.price == nil else { return false }
        let isNamed = posting.costBasis != nil
        guard isNamed || index < moves.fees.count else { return true }
        var (left, isReceived) = (Decimal.zero, false)
        for (other, received) in postings.enumerated() where received.amount.commodity == posting.amount.commodity {
            if (received.amount.quantity < 0) == (posting.amount.quantity < 0) {
                if received.price == nil, moves.types[other] == .dispose { left += received.amount.quantity }
            } else if !context.isLiability(received.accountName), !mayHoldLots(received) {
                left += received.amount.quantity
                isReceived = isReceived || received.kind == .real && !isTracked(received)
            }
        }
        return isNamed ? left == 0 : isReceived
    }
}
