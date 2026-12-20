import Foundation

extension LotEngine {
    /// Works out the gain `disposals` realise, one amount per commodity they
    /// were sold for, a profit negative as a revenue is, and settles it with
    /// the gain postings of `entry`, at `gains`: an elided one takes it, the
    /// written ones are checked against it, and where the entry writes none,
    /// the generated postings this returns hold it.
    ///
    /// The gain is kept exact, as hledger 2.0 keeps it: a written gain that
    /// matches it at the places the entry writes the commodity with is
    /// stored at its exact value, and only shown as written.
    mutating func realise(
        _ disposals: [Disposal], gains: [Int], in entry: Transaction, into out: inout [[Posting]],
    ) -> [Posting] {
        guard let calculated = calculatedGains(disposals, entry) else { return [] }
        for index in gains {
            for piece in out[index].indices {
                out[index][piece].lotReading = LotReading(type: .gain)
            }
        }
        guard !gains.isEmpty else {
            return calculated.filter { !$0.isZero }.map { gain in
                var posting = Posting(accountName: gainAccount(), amount: gain)
                posting.lotReading = LotReading(type: .gain, isGenerated: true)
                return posting
            }
        }
        let written = gains.filter { !entry.postings[$0].isElidedGain }
        let remainders = calculated.map { gain in
            written.map { entry.postings[$0].amount }.filter { $0.commodity == gain.commodity }.reduce(gain, -)
        }
        if let elided = gains.first(where: { entry.postings[$0].isElidedGain }) {
            let left = remainders.filter { !$0.isZero }
            guard !remainders.isEmpty else { return [] }
            out[elided] = (left.isEmpty ? remainders.prefix(1) : left[...]).map { amount in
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
    /// it. `nil` where a disposal has no price and gives nothing away in
    /// kind, which is reported.
    private mutating func calculatedGains(_ disposals: [Disposal], _ entry: Transaction) -> [Amount]? {
        var gains: [Amount] = []
        var isPriced = true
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
            let sign: Decimal = posting.amount.quantity < 0 ? 1 : -1
            let bases = disposal.parts.compactMap(\.cost).map { $0 * sign }
            for amount in [price.cost(of: posting.amount.quantity)] + bases {
                if let index = gains.firstIndex(where: { $0.commodity == amount.commodity }) {
                    gains[index] += amount
                } else {
                    gains.append(amount)
                }
            }
        }
        // Sorted by symbol, as hledger 2.0 orders the postings it generates:
        // by code point, `$` before `EUR`.
        let symbols = { (lhs: Amount, rhs: Amount) in
            lhs.commodity.unicodeScalars.lexicographicallyPrecedes(rhs.commodity.unicodeScalars)
        }
        return isPriced ? gains.sorted(by: symbols) : nil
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
