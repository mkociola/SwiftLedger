import Foundation

extension LotEngine {
    /// What one disposal took: the posting, priced, and the units of each
    /// lot it took them from, for the gain it realises.
    struct Disposal {
        var posting: Posting
        var parts: [(basis: CostBasis, quantity: Decimal)]
    }

    /// `entry` as hledger 2.0 reads it with lots tracked, or `nil` where
    /// that changes nothing. Its failures are added to `failures`.
    mutating func process(_ entry: Transaction) -> Transaction? {
        var postings = entry.postings
        let tracked = postings.indices.filter { isTracked(postings[$0]) }
        pricingBases(&postings, except: Set(tracked))
        guard !tracked.isEmpty else { return postings == entry.postings ? nil : derived(entry, postings) }
        if let (index, reason) = unsupported(tracked, in: entry) {
            fail(.notYetSupported, "SwiftLedger does not yet track \(reason)", in: entry, at: index)
            return derived(entry, postings)
        }
        let before = failures.count
        let gains = TransactionBalancing.gains(in: entry.postings, written: entry.writtenDigits, lots: &context)
        // Disposals are priced first, so that an acquisition beside them is
        // paid for by what they fetch.
        for index in tracked where postings[index].amount.quantity < 0 && !isInKind(index, in: postings) {
            if postings[index].price == nil, let total = inferredTotal(for: index, in: postings, gains: gains) {
                postings[index].price = .total(total)
            }
        }
        var out = postings.map { [$0] }
        var disposals: [Disposal] = []
        for index in tracked {
            if postings[index].amount.quantity < 0 {
                out[index] = dispose(index, of: postings, in: entry, into: &disposals)
            } else {
                out[index] = [acquire(index, of: postings, in: entry, gains: gains)]
            }
        }
        guard failures.count == before else { return derived(entry, out.flatMap(\.self)) }
        let generated = realise(disposals, gains: gains, in: entry, into: &out)
        return derived(entry, out.flatMap(\.self) + generated)
    }

    /// `entry` with `postings` in place of the ones its file writes, which
    /// it keeps to be compared and written by.
    private func derived(_ entry: Transaction, _ postings: [Posting]) -> Transaction {
        var copy = entry
        copy.writtenPostings = entry.postings
        copy.postings = postings
        copy.writtenDigits = nil
        return copy
    }

    /// Whether `posting` moves units in lots: a lot posting
    /// (`LotContext.isLotPosting(_:)`) that moves some, to an account that
    /// is no expense, revenue or equity, which hledger 2.0 leaves
    /// unclassified.
    mutating func isTracked(_ posting: Posting) -> Bool {
        guard posting.kind == .real, posting.amount.quantity != 0, context.isLotPosting(posting) else { return false }
        return ![.expense, .revenue, .equity].contains(context.type(of: posting)?.base)
    }

    /// Gives each posting of `postings` outside `tracked` that adds to a lot
    /// with no price of its own the lot's cost as its price, as hledger 2.0
    /// shows it: a virtual posting's, or an expense's.
    private func pricingBases(_ postings: inout [Posting], except tracked: Set<Int>) {
        for index in postings.indices where !tracked.contains(index) && postings[index].price == nil {
            postings[index].price = postings[index].basisPrice(isLiability: false)
        }
    }

    /// The first of `tracked`, lot postings of `entry`, needing a reading
    /// not built yet, and which.
    private mutating func unsupported(_ tracked: [Int], in entry: Transaction) -> (Int, String)? {
        for index in tracked {
            let posting = entry.postings[index]
            if context.isLiability(posting.accountName) {
                return (index, "short lots, held in a liability account")
            }
            let method = method(of: Holding(account: posting.accountName, commodity: posting.amount.commodity))
            if method.hasPrefix("AVERAGE") || method.hasSuffix("ALL") {
                return (index, "lots taken by the \(method) method")
            }
            if isTransfer(index, in: entry.postings) {
                return (index, "lots transferred between accounts")
            }
        }
        return nil
    }

    /// Whether the lot posting at `index` moves its units to or from another
    /// account that keeps them, an asset or equity, rather than buying or
    /// selling them, as hledger 2.0 reads a transfer.
    private mutating func isTransfer(_ index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        let isNegative = posting.amount.quantity < 0
        var others: [Int] = []
        for other in postings.indices where other != index && postings[other].kind == .real {
            let amount = postings[other].amount
            if amount.commodity == posting.amount.commodity, amount.quantity != 0, (amount.quantity < 0) != isNegative {
                others.append(other)
            }
        }
        if isNegative, posting.price != nil { return others.contains { isTracked(postings[$0]) } }
        let keeping = others.filter { [nil, .asset, .equity].contains(context.type(of: postings[$0])?.base) }
        if isNegative { return !keeping.isEmpty }
        return posting.price == nil && posting.costBasis?.cost == nil && keeping.contains { !isTracked(postings[$0]) }
    }

    /// Whether the disposal at `index` gives its units away in kind, to an
    /// expense or a revenue posting of the same commodity.
    mutating func isInKind(_ index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        guard posting.price == nil else { return false }
        return postings.contains { other in
            other.kind == .real && other.amount.commodity == posting.amount.commodity && other.amount.quantity > 0
                && [.expense, .revenue].contains(context.type(of: other)?.base)
        }
    }

    /// What the other postings of `postings` pay for, or fetch for, the lot
    /// posting at `index`, as its total price: minus what they add up to at
    /// cost, the gains left out, when that is in one other commodity alone.
    private mutating func inferredTotal(for index: Int, in postings: [Posting], gains: [Int]) -> Amount? {
        let posting = postings[index]
        let priced = context.balancing(postings)
        var sums: [String: Amount] = [:]
        for other in priced.indices where other != index && !gains.contains(other) && priced[other].kind == .real {
            let cost = priced[other].atCost
            guard cost.commodity != posting.amount.commodity else { continue }
            sums[cost.commodity] = sums[cost.commodity].map { $0 + cost } ?? cost
        }
        let left = sums.values.filter { !$0.isZero }
        guard left.count == 1, let sum = left.first else { return nil }
        let quantity = posting.amount.quantity < 0 ? sum.quantity : -sum.quantity
        return Amount(quantity: quantity, commodity: sum.commodity, commodityIsPrefix: sum.commodityIsPrefix)
    }

    // MARK: - Acquisitions

    /// The posting at `index`, which adds to a lot, as hledger 2.0 reads
    /// it: its lot dated by the lot it writes or by the entry, and costed by
    /// the lot it writes, by its price, or by what the other postings pay.
    private mutating func acquire(
        _ index: Int, of postings: [Posting], in entry: Transaction, gains: [Int],
    ) -> Posting {
        var posting = postings[index]
        let commodity = posting.amount.commodity
        let written = posting.costBasis
        let cost: Amount
        if let price = posting.price {
            cost = checkedCost(written, price.cost(of: posting.amount.quantity) / posting.amount.quantity, entry, index)
        } else if let basisCost = written?.cost {
            cost = basisCost
            posting.price = .perUnit(basisCost)
        } else if let total = inferredTotal(for: index, in: postings, gains: gains) {
            cost = total / posting.amount.quantity
            posting.price = .total(total)
        } else {
            fail(.noAcquisitionCost, "\(commodity) is lotful but this acquire posting has no cost basis or price.",
                 in: entry, at: index)
            return posting
        }
        let basis = CostBasis(date: written?.date ?? entry.date, label: written?.label, cost: cost)
        let identity = "\(commodity) \(basis.date?.description ?? "") \(basis.label ?? "")"
        if !made.insert(identity).inserted {
            let reason = basis.label == nil ? "automatic labels for lots" : "a lot label used twice"
            fail(.notYetSupported, "SwiftLedger does not yet track \(reason)", in: entry, at: index)
        }
        held[Holding(account: posting.accountName, commodity: commodity), default: []]
            .append(HeldLot(basis: basis, quantity: posting.amount.quantity))
        posting.costBasis = basis
        posting.lotReading = LotReading(type: .acquire)
        return posting
    }

    /// The cost of a lot `written` with a price costing `unit` apiece: the
    /// price's exact cost, when it rounds to the cost the lot writes at the
    /// places that writes it with, or else the lot's own, reported.
    private mutating func checkedCost(
        _ written: CostBasis?, _ unit: Amount, _ entry: Transaction, _ index: Int,
    ) -> Amount {
        guard let basisCost = written?.cost, basisCost.commodity == unit.commodity else { return written?.cost ?? unit }
        let places = written?.isTotal == true ? 38 : written?.places ?? Self.places(of: basisCost.quantity)
        guard Self.rounded(unit.quantity, places) != basisCost.quantity else { return unit }
        fail(.basisDiffersFromCost, "This acquire posting's cost basis (\(basisCost)) differs from its "
            + "transacted cost (\(unit)).", in: entry, at: index)
        return basisCost
    }

    /// `value` rounded half to even to `places` decimal places.
    static func rounded(_ value: Decimal, _ places: Int, _ mode: NSDecimalNumber.RoundingMode = .bankers) -> Decimal {
        var (input, output) = (value, Decimal())
        NSDecimalRound(&output, &input, places, mode)
        return output
    }

    /// The decimal places `value` needs.
    static func places(of value: Decimal) -> Int {
        max(0, -value.exponent)
    }
}

extension Amount {
    static func += (lhs: inout Amount, rhs: Amount) {
        lhs = lhs + rhs
    }

    /// This amount divided among `quantity` units.
    static func / (lhs: Amount, rhs: Decimal) -> Amount {
        Amount(quantity: lhs.quantity / rhs, commodity: lhs.commodity, commodityIsPrefix: lhs.commodityIsPrefix)
    }
}
