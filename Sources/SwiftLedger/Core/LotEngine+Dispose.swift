import Foundation

extension LotEngine {
    /// The posting at `index`, which takes units from lots, as hledger 2.0
    /// reads it: one posting per lot it takes from, each naming its lot. A
    /// disposal that cannot take its units takes none and stays as written.
    mutating func dispose(
        _ index: Int, of postings: [Posting], in entry: Transaction, into disposals: inout [Disposal],
    ) -> [Posting] {
        let posting = postings[index]
        let commodity = posting.amount.commodity
        guard posting.price != nil || isInKind(index, in: postings) else {
            fail(.noSellingPrice, "dispose posting has no transacted price (selling price) for \(commodity)",
                 in: entry, at: index)
            return [posting]
        }
        let holding = Holding(account: posting.accountName, commodity: commodity)
        guard let parts = take(-posting.amount.quantity, from: holding, selector: posting.costBasis, entry, index)
        else { return [posting] }
        disposals.append(Disposal(posting: posting, parts: parts))
        return parts.enumerated().map { offset, part in
            var split = posting
            split.costBasis = part.basis
            split.lotReading = LotReading(type: .dispose, isSplit: parts.count > 1)
            guard parts.count > 1 else { return split }
            split.amount = Amount(
                quantity: -part.quantity, commodity: commodity, commodityIsPrefix: posting.amount.commodityIsPrefix,
            )
            if case let .total(total)? = posting.price {
                split.price = .perUnit(total / abs(posting.amount.quantity))
            }
            if offset < parts.count - 1 { split.balanceAssertion = nil }
            return split
        }
    }

    /// Takes `quantity` units from the lots of `holding` that `selector`
    /// names, in the order its method takes them, or reports why it cannot
    /// and takes none.
    private mutating func take(
        _ quantity: Decimal, from holding: Holding, selector: CostBasis?, _ entry: Transaction, _ index: Int,
    ) -> [(basis: CostBasis, quantity: Decimal)]? {
        let (commodity, account) = (holding.commodity, holding.account)
        let lots = (held[holding] ?? []).enumerated().filter { $0.element.quantity > 0 }
        guard !lots.isEmpty else {
            fail(.noLotsAvailable, "no \(commodity) lots available for disposal from account \(account) on "
                + "\(entry.date)", in: entry, at: index)
            return nil
        }
        let selector = selector.flatMap { $0.date == nil && $0.label == nil && $0.cost == nil ? nil : $0 }
        let matches = lots.filter { lot in selector.map { Self.matches($0, lot.element.basis) } ?? true }
        guard !matches.isEmpty, let ordered = ordered(matches, of: holding, selector: selector, entry, index) else {
            if matches.isEmpty, let selector {
                fail(.noLotsMatching, "no lots matching \(Self.text(selector)) for commodity \(commodity) in "
                    + "account \(account) on \(entry.date)", in: entry, at: index)
            }
            return nil
        }
        let available = ordered.reduce(Decimal.zero) { $0 + $1.element.quantity }
        guard available >= quantity else {
            fail(.insufficientLots, "Insufficient lots for commodity \(commodity) in account \(account): need "
                + "\(quantity) but only \(available) available", in: entry, at: index)
            return nil
        }
        var (remaining, parts) = (quantity, [(basis: CostBasis, quantity: Decimal)]())
        for (offset, lot) in ordered where remaining > 0 {
            let taken = min(remaining, lot.quantity)
            held[holding]?[offset].quantity -= taken
            parts.append((lot.basis, taken))
            remaining -= taken
        }
        return parts
    }

    /// `matches` in the order the method of `holding` takes them, or `nil`
    /// where SPECID wants a selector naming one lot and has none.
    private mutating func ordered(
        _ matches: [(offset: Int, element: HeldLot)], of holding: Holding, selector: CostBasis?,
        _ entry: Transaction, _ index: Int,
    ) -> [(offset: Int, element: HeldLot)]? {
        let method = method(of: holding)
        if method == "SPECID", selector == nil {
            fail(.selectorRequired, "SPECID requires a lot selector on dispose postings", in: entry, at: index)
            return nil
        }
        if method == "SPECID", matches.count > 1 {
            fail(.ambiguousSelector, "lot selector is ambiguous, matches \(matches.count) lots in account "
                + "\(holding.account)", in: entry, at: index)
            return nil
        }
        let fifo = matches.sorted { lhs, rhs in
            let (left, right) = (lhs.element.basis, rhs.element.basis)
            if left.date != right.date { return (left.date ?? entry.date) < (right.date ?? entry.date) }
            if left.label != right.label { return (left.label ?? "") < (right.label ?? "") }
            return lhs.offset < rhs.offset
        }
        switch method {
        case "LIFO": return fifo.reversed()
        case "HIFO":
            let costs = fifo.map { $0.element.basis.cost?.quantity ?? .zero }
            return fifo.indices.sorted { costs[$0] == costs[$1] ? $0 < $1 : costs[$0] > costs[$1] }.map { fifo[$0] }
        default: return fifo
        }
    }

    /// Whether `selector` names `lot`: the same date and label where it
    /// writes them, and a cost that the lot's rounds to, half to even, at
    /// the places the selector writes it with.
    private static func matches(_ selector: CostBasis, _ lot: CostBasis) -> Bool {
        if let date = selector.date, date != lot.date { return false }
        if let label = selector.label, label != lot.label { return false }
        guard let cost = selector.cost else { return true }
        guard let lotCost = lot.cost, lotCost.commodity == cost.commodity else { return false }
        return rounded(lotCost.quantity, selector.places ?? places(of: cost.quantity)) == cost.quantity
    }

    /// A selector as hledger 2.0 quotes it: as written, or, for one a lot
    /// subaccount's name gives, in its parts.
    private static func text(_ selector: CostBasis) -> String {
        if let written = selector.written, written.hasPrefix("{") { return written }
        let parts = [selector.date?.description, selector.label.map { "\"\($0)\"" }, selector.cost?.description]
        return "{" + parts.compactMap(\.self).joined(separator: ", ") + "}"
    }
}
