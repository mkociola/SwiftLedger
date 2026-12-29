import Foundation

extension LotEngine {
    /// What an entry realises in one commodity: `exact` as its proceeds and
    /// costs sum up, and `booked` without the last digits a quotient among
    /// them is off by.
    private struct Gain {
        var exact: Amount
        var booked: Amount
    }

    /// Works out the gain `disposals` realise, one amount per commodity they
    /// were sold for, a profit negative as a revenue is, and settles it with
    /// the gain postings of `entry`, at `gains`: an elided one takes it, the
    /// written ones are checked against it, and where the entry writes none,
    /// the generated postings this returns hold it.
    ///
    /// The gain is kept exact, as hledger 2.0 keeps it: a written gain that
    /// matches it at the places the entry writes the commodity with is
    /// stored at its exact value, and only shown as written.
    ///
    /// A payment or a cost shared unevenly leaves a gain a last digit off,
    /// $2.99…9 for $3, which would never add up to nothing in a balance, so
    /// it is booked without the last digits of what it is summed from
    /// (`significantPlaces(of:)`). One of prices and costs that were not
    /// divided is exact, and booked whole. A gain of those digits alone still
    /// generates its posting, of zero, as hledger 2.0 generates it.
    ///
    /// hledger 2.0 books the gain as one amount in every commodity it was
    /// summed in, so beside a gain of $50 one of nothing in euros is booked
    /// as well, as `0 EUR`, and an elided posting takes both.
    mutating func realise(
        _ disposals: [Disposal], gains: [Int], in entry: Transaction, into out: inout [[Posting]],
    ) -> [Posting] {
        guard let gained = calculatedGains(disposals, beside: out.compactMap(\.first), entry) else { return [] }
        let calculated = gained.map(\.booked)
        for index in gains {
            for piece in out[index].indices {
                out[index][piece].lotReading = LotReading(type: .gain)
            }
        }
        guard !gains.isEmpty else {
            // Only a sale has a gain generated for it: units given away or
            // transferred leave what `untrackedGains` adds unbooked.
            guard disposals.contains(where: { $0.posting.price != nil }),
                  gained.contains(where: { !$0.exact.isZero }) else { return [] }
            return gained.map { gain in
                var posting = Posting(accountName: gainAccount(), amount: gain.booked)
                posting.lotReading = LotReading(type: .gain, isGenerated: true)
                return posting
            }
        }
        let written = gains.filter { !entry.postings[$0].isElidedGain }
        let remainders = calculated.map { gain in
            written.map { entry.postings[$0].amount }.filter { $0.commodity == gain.commodity }.reduce(gain, -)
        }
        if let elided = gains.first(where: { entry.postings[$0].isElidedGain }) {
            guard !remainders.isEmpty else { return [] }
            out[elided] = remainders.map { amount in
                var posting = out[elided][0]
                posting.amount = amount
                return posting
            }
            return []
        }
        settle(written, calculated: calculated, remainders: remainders, in: entry, into: &out)
        return []
    }

    /// The gain of each of `disposals`, summed per commodity, sorted by
    /// symbol: what it was sold for, less what its lots cost,
    /// each in its own commodity, so that a lot bought in euros and sold
    /// for dollars realises a gain in both, as hledger 2.0 books it. A
    /// short lot covered gains what it was sold short for less what covers
    /// it. The lots that `postings`, those of `entry` as read so far, price
    /// outside of lot tracking count as well (`untrackedGains(in:)`). `nil`
    /// where a disposal has no price and gives nothing away in kind, which
    /// is reported.
    private mutating func calculatedGains(
        _ disposals: [Disposal], beside postings: [Posting], _ entry: Transaction,
    ) -> [Gain]? {
        var amounts = untrackedGains(in: postings)
        var (isPriced, isDivided) = (true, false)
        for disposal in disposals {
            let posting = disposal.posting
            guard let price = posting.price else {
                // One naming no lot is taken by any method and realises
                // no gain without a price, as hledger 2.0 reads it.
                guard !disposal.isInKind, posting.costBasis != nil else { continue }
                fail(.noSellingPrice, "dispose posting has no transacted price (selling price) for "
                    + posting.amount.commodity, in: entry, at: disposal.index)
                isPriced = false
                continue
            }
            // A price per unit the file does not write shares a payment.
            let isShared = if case .perUnit = price { entry.postings[disposal.index].price == nil } else { false }
            let isQuotient = isShared || disposal.parts.contains { $0.basis.cost.map(Self.isQuotient) ?? false }
            guard !isAtCost(disposal, sold: price, isQuotient: isQuotient) else {
                amounts.append(price.amount * 0)
                continue
            }
            if isQuotient { isDivided = true }
            let sign: Decimal = posting.amount.quantity < 0 ? 1 : -1
            amounts.append(price.cost(of: posting.amount.quantity))
            amounts += disposal.parts.compactMap(\.cost).map { $0 * sign }
        }
        guard isPriced else { return nil }
        // Sorted by symbol, as hledger 2.0 orders the postings it generates:
        // by code point, `$` before `EUR`.
        return Dictionary(grouping: amounts, by: \.commodity).values.map { terms in
            let exact = terms.dropFirst().reduce(terms[0], +)
            let places = Self.significantPlaces(of: terms.reduce(0) { $0 + abs($1.quantity) })
            let booked = isDivided ? Self.rounded(exact.quantity, places) : exact.quantity
            return Gain(exact: exact, booked: Amount(
                quantity: booked, commodity: exact.commodity, commodityIsPrefix: exact.commodityIsPrefix,
            ))
        }.sorted { lhs, rhs in
            lhs.exact.commodity.unicodeScalars.lexicographicallyPrecedes(rhs.exact.commodity.unicodeScalars)
        }
    }

    /// Whether every unit of `disposal` fetches at `price` what its lot cost
    /// a unit. Such a sale realises nothing, in hledger 2.0 too, even where
    /// both are quotients, whose units add up to a last digit less than the
    /// total they came from. A quotient worked out another way may be that
    /// digit off as well, so the two are compared without the last digits,
    /// but only where one of them was divided: two the file writes are exact.
    private func isAtCost(_ disposal: Disposal, sold price: PostingPrice, isQuotient: Bool) -> Bool {
        let units = abs(disposal.posting.amount.quantity)
        var (fetched, isQuotient) = (price.amount, isQuotient)
        if case let .total(total) = price { (fetched, isQuotient) = (total / units, true) }
        let places = Self.significantPlaces(of: fetched.quantity)
        return disposal.parts.allSatisfy { part in
            guard let cost = part.basis.cost, cost.commodity == fetched.commodity else { return false }
            return isQuotient ? Self.rounded(cost.quantity - fetched.quantity, places) == 0 : cost == fetched
        }
    }

    /// What those of `postings` that move no lot, but have both a lot cost
    /// and a price, add to its gain: their units at the price, less at
    /// the lot cost. A broker's fee taken in stock, `0.1 ETSY {$80} @ $90`
    /// in an expense account beside the sale of `-5 ETSY`, was never sold,
    /// so hledger 2.0 takes its $1 back out of the $50 the five units
    /// realise. It reads any such posting so, a virtual one or one in
    /// another commodity included, by the cost and price it writes, whatever
    /// lots the sale took. One writing no price, `0.1 FOO {8 EUR}`, was
    /// given its lot cost as one (`LotContext.pricingBases(_:elided:)`) and adds
    /// nothing, in euros. One writing no lot cost, `0.1 ETSY @ $90` or
    /// `{}`, changes nothing.
    private mutating func untrackedGains(in postings: [Posting]) -> [Amount] {
        postings.flatMap { posting -> [Amount] in
            let quantity = posting.amount.quantity
            guard let price = posting.price, let basis = posting.costBasis, let cost = basis.cost,
                  !isTracked(posting) else { return [] }
            let atBasis = basis.total(of: quantity).map(PostingPrice.total) ?? .perUnit(cost)
            return [price.cost(of: quantity), atBasis.cost(of: quantity).negated]
        }
    }

    /// Checks the gain postings at `written` against `calculated`, per
    /// commodity at the places the entry writes it with, and stores the
    /// exact gain on the last one of each commodity where they match. They
    /// match within half a unit of the last place, a tie included, as
    /// hledger 2.0 takes them: a gain of $0.625 may be written $0.62 or
    /// $0.63.
    private mutating func settle(
        _ written: [Int], calculated: [Amount], remainders: [Amount], in entry: Transaction,
        into out: inout [[Posting]],
    ) {
        let commodities = Set(calculated.map(\.commodity) + written.map { entry.postings[$0].amount.commodity })
        for commodity in commodities {
            let total = written.map { entry.postings[$0].amount }.filter { $0.commodity == commodity }
                .reduce(Decimal.zero) { $0 + $1.quantity }
            let gain = calculated.first { $0.commodity == commodity }?.quantity ?? .zero
            let places = places(of: commodity, in: entry)
            guard abs(gain - total) * 2 <= Decimal(sign: .plus, exponent: -places, significand: 1) else {
                fail(.wrongGain, "This disposal's realised gain amount is wrong.", in: entry, at: written.first)
                return
            }
        }
        for remainder in remainders where !remainder.isZero {
            guard let last = written.last(where: { entry.postings[$0].amount.commodity == remainder.commodity })
            else { continue }
            out[last][0].amount += remainder
        }
    }

    /// The most decimal places `entry` writes an amount in `commodity` with,
    /// costs left out.
    private func places(of commodity: String, in entry: Transaction) -> Int {
        entry.postings.indices
            .filter { entry.postings[$0].amount.commodity == commodity }
            .map { entry.writtenDigits?[$0].amount ?? Self.places(of: entry.postings[$0].amount.quantity) }
            .max() ?? 0
    }
}
