import Foundation

extension LotEngine {
    /// The posting at `index`, which adds to a lot, as hledger 2.0 reads
    /// it: its lot dated by the lot it writes or by the entry, and costed by
    /// the lot it writes, by its price, or by what the other postings pay.
    ///
    /// The lot keeps the places its cost was written with, where it was,
    /// for a selector to name it by (`matches(_:_:)`).
    mutating func acquire(_ index: Int, of postings: [Posting], in entry: Transaction, gains: [Int]) -> Posting {
        var posting = postings[index]
        let quantity = abs(posting.amount.quantity)
        let written = posting.costBasis
        let cost: Amount
        var total: Amount
        var places: Int?
        if let price = posting.price {
            let paid = price.cost(of: posting.amount.quantity)
            let unit = paid / posting.amount.quantity
            let digits = entry.writtenDigits?[index]
            let unitPlaces = if case .perUnit = price { digits?.price } else { Int?.none }
            cost = checkedCost(written, unit, unitPlaces, entry, index)
            total = cost.commodity == paid.commodity && cost == unit ? paid : cost * quantity
            places = cost != unit ? written?.places : unitPlaces
        } else if let basisCost = written?.cost {
            (cost, total) = (basisCost, written?.total(of: quantity) ?? basisCost * quantity)
            places = written?.places
            // An entry that moves the units it acquires, rather than paying
            // for them, shows no price, as hledger 2.0 prints it.
            if context.balancing(postings)[index].price != nil { posting.price = .perUnit(basisCost) }
        } else if let price = inferredPrice(for: index, in: postings, gains: gains) {
            posting.price = price
            let paid = Self.paid(by: price, for: posting.amount.quantity)
            // Paid is what the units cost, a short sale's included, so it is
            // shared among them by their number, whichever way they move.
            (cost, total) = (paid / quantity, paid)
        } else {
            fail(.noAcquisitionCost, noCost(posting), in: entry, at: index)
            return posting
        }
        if total.quantity < 0 { total = total.negated }
        var basis = CostBasis(date: written?.date ?? entry.date, label: written?.label, cost: cost)
        basis.places = places
        guard let lot = newLot(basis, costing: total, for: posting, entry, index) else { return posting }
        posting.costBasis = lot.basis
        posting.lotReading = LotReading(type: .acquire, isPooled: lot.isPooled)
        return posting
    }

    /// What an inferred `price` pays for `quantity` units, signed as the
    /// total `inferredPrice(for:in:gains:)` gives.
    private static func paid(by price: PostingPrice, for quantity: Decimal) -> Amount {
        switch price {
        case let .total(paid): paid
        case let .perUnit(unit): unit * abs(quantity)
        }
    }

    /// The cost of a lot `written` with a price costing `unit` apiece: the
    /// price's exact cost, when it rounds to the cost the lot writes at the
    /// places that writes it with, or else the lot's own, reported.
    /// `unitPlaces` are the places the price was written with, for the
    /// message. A total cost `{{$100}}` writes its unit cost with the places
    /// the total shows, or the more a quotient that does not come out even
    /// needs, as hledger 2.0 compares them: `10 ABC {{$100}} @ $10.04`
    /// agrees, and `3 ABC {{$100}} @ $33.33` does not.
    private mutating func checkedCost(
        _ written: CostBasis?, _ unit: Amount, _ unitPlaces: Int?, _ entry: Transaction, _ index: Int,
    ) -> Amount {
        guard let basisCost = written?.cost, basisCost.commodity == unit.commodity else { return written?.cost ?? unit }
        let quotientPlaces = Self.places(of: basisCost.quantity)
        let places = written?.isTotal == true
            ? max(written?.places ?? 0, quotientPlaces) : written?.places ?? quotientPlaces
        guard Self.rounded(unit.quantity, places) != basisCost.quantity else { return unit }
        // hledger 2.0 compares the two in an asset or liability alone:
        // elsewhere, an equity or expense account or one nothing types, the
        // lot keeps the cost it names.
        guard [.asset, .liability].contains(context.type(of: entry.postings[index])?.base) else { return basisCost }
        let basisPlaces = written?.isTotal == true ? nil : written?.places
        fail(.basisDiffersFromCost, "This acquire posting's cost basis (\(shown(basisCost, places: basisPlaces))) "
            + "differs from its transacted cost (\(shown(unit, places: unitPlaces))).", in: entry, at: index)
        return basisCost
    }

    /// Adds the units `posting` brings in, costing `cost` in all, to its
    /// account, as a new lot: `basis`, numbered where hledger 2.0 numbers it
    /// (`LotEngine.numbered`), and reported where its date and label are a
    /// lot's already, which hledger 2.0 keeps unique across accounts. In an
    /// AVERAGE pool the lot re-averages the pool's cost, and its name leaves
    /// the cost out; one costed in another commodity than the pool's is
    /// reported and not made (`refusesAverage`).
    ///
    /// A lot an opening entry brings in from equity, `isOpening`, is no
    /// acquisition, and hledger 2.0 leaves it out of the count that numbers
    /// a day's lots. Any lot with no label whose date is taken by one with
    /// no label already gets the next free number instead, as hledger 2.0
    /// numbers it, rather than be reported as the same lot.
    mutating func newLot(
        _ basis: CostBasis, costing cost: Amount?, for posting: Posting, _ entry: Transaction, _ index: Int,
        isOpening: Bool = false,
    ) -> (basis: CostBasis, isPooled: Bool)? {
        var basis = basis
        let holding = Holding(account: posting.accountName, commodity: posting.amount.commodity)
        let quantity = abs(posting.amount.quantity)
        let (commodity, date) = (holding.commodity, basis.date?.description ?? "")
        let day = "\(commodity) \(date)"
        var isNumbered = false
        if basis.label == nil {
            if !isOpening { unlabelled[day, default: 0] += 1 }
            if numbered.contains(day) || made["\(day) "] != nil {
                var number = nextNumber[day] ?? 1
                while made["\(day) \(String(format: "%04d", number))"] != nil {
                    number += 1
                }
                nextNumber[day] = number + 1
                let places = basis.places
                basis = CostBasis(date: basis.date, label: String(format: "%04d", number), cost: basis.cost)
                basis.places = places
                isNumbered = true
            }
        }
        let identity = "\(day) \(basis.label ?? "")"
        if let wasNumbered = made[identity] {
            fail(.duplicateLot, wasNumbered && !isNumbered
                ? "duplicate lot id: \(text(basis)) for commodity \(commodity)"
                : "lot id is not unique: commodity \(commodity), date \(date), label \"\(basis.label ?? "")\"",
                in: entry, at: wasNumbered && !isNumbered ? index : nil)
        } else {
            made[identity] = isNumbered
        }
        guard !refusesAverage(cost.map { [$0] } ?? [], into: holding, entry, index) else { return nil }
        let places = writtenPlaces(of: [index], in: entry) ?? Self.places(of: quantity)
        held[holding, default: []].append(HeldLot(basis: basis, quantity: quantity, cost: cost, places: places))
        guard let key = poolKey(of: holding), let cost else { return (basis, false) }
        pools[key] = pools[key].map { Pool(quantity: $0.quantity + quantity, cost: $0.cost + cost) }
            ?? Pool(quantity: quantity, cost: cost)
        return (basis, true)
    }

    /// Whether `costs`, of units coming into `holding`, cannot join its
    /// AVERAGE pool, which is reported: hledger 2.0 averages costs of one
    /// commodity only. A pool emptied by its disposals holds no cost, and
    /// takes any.
    mutating func refusesAverage(
        _ costs: [Amount], into holding: Holding, _ entry: Transaction, _ index: Int?,
    ) -> Bool {
        guard let key = poolKey(of: holding) else { return false }
        let commodities = Set(costs.map(\.commodity) + (pools[key].map { [$0.cost.commodity] } ?? []))
        guard commodities.count > 1 else { return false }
        fail(.mixedPoolCommodities, "cannot average lots with different cost commodities", in: entry, at: index)
        return true
    }
}
