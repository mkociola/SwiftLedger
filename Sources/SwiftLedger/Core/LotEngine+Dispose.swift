import Foundation

extension LotEngine {
    /// The posting at `index`, which takes units from lots, as hledger 2.0
    /// reads it: one posting per lot it takes from, each naming its lot. A
    /// disposal that cannot take its units takes none and stays as written.
    /// Whether it has the price it needs is asked with its gain
    /// (`realise`), after every posting of the entry took its lots, as
    /// hledger 2.0 asks it.
    mutating func dispose(
        _ index: Int, of postings: [Posting], in entry: Transaction, into moves: inout Moves,
    ) -> [Posting] {
        let posting = postings[index]
        guard let parts = take(posting, for: "disposal", entry, index) else { return [posting] }
        moves.taken[index] = parts
        let isFee = moves.fees.indices.contains(index)
        let isInKind = isInKind(index, of: postings, moves)
        moves.disposals.append(Disposal(posting: posting, index: index, parts: parts, isInKind: isInKind))
        return split(posting, into: parts, as: .dispose, generated: isFee)
    }

    /// Takes the units `posting` moves out of the lots of its account that
    /// its lot names, in the order its method takes them, or reports why it
    /// cannot and takes none. `purpose` is hledger's word for the move.
    mutating func take(_ posting: Posting, for purpose: String, _ entry: Transaction, _ index: Int) -> [Part]? {
        let holding = Holding(account: posting.accountName, commodity: posting.amount.commodity)
        let quantity = abs(posting.amount.quantity)
        let (commodity, account) = (holding.commodity, holding.account)
        let lots = held[holding] ?? []
        guard !lots.isEmpty else {
            fail(.noLotsAvailable, "no \(commodity) lots available for \(purpose) from account \(account) on "
                + "\(entry.date)", in: entry, at: index)
            return nil
        }
        let selector = Self.selector(of: posting)
        let matches = lots.indices.filter { lot in
            selector.map { Self.matches($0, pooledBasis(of: lots[lot], in: holding)) } ?? true
        }
        guard !matches.isEmpty, let ordered = ordered(matches, of: holding, for: posting, entry, index) else {
            if matches.isEmpty, let selector {
                fail(.noLotsMatching, "no lots matching \(text(selector)) for commodity \(commodity) in "
                    + "account \(account) on \(entry.date)", in: entry, at: index)
            }
            return nil
        }
        let available = matches.reduce(Decimal.zero) { $0 + lots[$1].quantity }
        guard available >= quantity else {
            fail(.insufficientLots, "Insufficient lots for commodity \(commodity) in account \(account): need "
                + "\(shown(quantity, places: writtenPlaces(of: [index], in: entry))) but only "
                + "\(shown(available, places: matches.map { lots[$0].places }.max())) available", in: entry, at: index)
            return nil
        }
        var (remaining, taking) = (quantity, [Int]())
        for lot in ordered where remaining > 0 {
            taking.append(lot)
            remaining -= lots[lot].quantity
        }
        guard isFirstEverywhere(taking.map { lots[$0] }, of: holding, selector: selector, entry, index) else {
            return nil
        }
        remaining = quantity
        let parts = taking.map { lot in
            let taken = min(remaining, lots[lot].quantity)
            remaining -= taken
            return takeUnits(taken, at: lot, of: holding)
        }
        // A lot taken whole is gone, and is no longer looked through.
        held[holding]?.removeAll { $0.quantity == 0 }
        return parts
    }

    /// Takes `quantity` units of the lot at `offset` of `holding`: what they
    /// cost, out of what the lot, or the AVERAGE pool it is in, has left.
    private mutating func takeUnits(_ quantity: Decimal, at offset: Int, of holding: Holding) -> Part {
        guard var lot = held[holding]?[offset] else { preconditionFailure("a lot taken is held") }
        var part = Part(basis: lot.basis, quantity: quantity, cost: nil, isPooled: false)
        if let key = poolKey(of: holding), var pool = pools[key] {
            let cost = quantity == pool.quantity
                ? pool.cost : Self.share(of: pool.cost, at: pool.unitCost, quantity, of: pool.quantity)
            part.basis = CostBasis(date: lot.basis.date, label: lot.basis.label, cost: pool.unitCost)
            part.isPooled = true
            part.cost = cost
            pool.quantity -= quantity
            pool.cost -= cost
            pools[key] = pool.quantity == 0 ? nil : pool
        } else if let total = lot.cost {
            part.cost = quantity == lot.quantity
                ? total : Self.share(of: total, at: lot.basis.cost, quantity, of: lot.quantity)
            lot.cost = total - (part.cost ?? total)
        }
        lot.quantity -= quantity
        lot.places = max(lot.places, Self.places(of: quantity))
        held[holding]?[offset] = lot
        return part
    }

    /// The lot `posting` names, unless it names none: `{}` takes any.
    static func selector(of posting: Posting) -> CostBasis? {
        posting.costBasis.flatMap { $0.date == nil && $0.label == nil && $0.cost == nil ? nil : $0 }
    }

    /// The first of `matches`, indices into the lots of `holding`, in the
    /// order its method takes them, as many as hold the units `posting`
    /// takes, or `nil` where SPECID wants a selector naming one lot and has
    /// none.
    /// Lots are mostly held in the order they were made, which is FIFO's,
    /// or LIFO's backwards. Otherwise the first left is picked a lot at a
    /// time: a disposal mostly takes one or two of many lots, and sorting
    /// them all for each made HIFO slow in the lots an account holds.
    private mutating func ordered(
        _ matches: [Int], of holding: Holding, for posting: Posting, _ entry: Transaction, _ index: Int,
    ) -> [Int]? {
        let method = method(of: holding)
        if method == "SPECID", Self.selector(of: posting) == nil {
            fail(.selectorRequired, "SPECID requires a lot selector on dispose postings", in: entry, at: index)
            return nil
        }
        if method == "SPECID", matches.count > 1 {
            fail(.ambiguousSelector, "lot selector is ambiguous, matches \(matches.count) lots in account "
                + "\(holding.account)", in: entry, at: index)
            return nil
        }
        let lots = held[holding] ?? []
        let first = { (lhs: Int, rhs: Int) in Self.precedes(lots[lhs].basis, lots[rhs].basis, by: method, entry.date) }
        if zip(matches, matches.dropFirst()).allSatisfy({ !first($1, $0) }) { return matches }
        let backwards = Array(matches.reversed())
        if zip(backwards, backwards.dropFirst()).allSatisfy({ first($0, $1) }) { return backwards }
        var (left, taken, remaining) = (matches, [Int](), abs(posting.amount.quantity))
        while remaining > 0, let next = left.indices.min(by: { lhs, rhs in
            first(left[lhs], left[rhs]) || !first(left[rhs], left[lhs]) && left[lhs] < left[rhs]
        }) {
            taken.append(left[next])
            remaining -= lots[left[next]].quantity
            left.swapAt(next, left.count - 1)
            left.removeLast()
        }
        return taken
    }

    /// Whether `method` takes lot `lhs` before lot `rhs`: FIFO the older,
    /// lots of one date in label order, LIFO the newer, HIFO the costlier,
    /// the older among equals. The AVERAGE methods take the oldest, at the
    /// pool's cost.
    static func precedes(_ lhs: CostBasis, _ rhs: CostBasis, by method: String, _ date: JournalDate) -> Bool {
        let older = { (lhs.date ?? date, lhs.label ?? "") < (rhs.date ?? date, rhs.label ?? "") }
        switch method {
        case "LIFO", "LIFOALL": return (rhs.date ?? date, rhs.label ?? "") < (lhs.date ?? date, lhs.label ?? "")
        case "HIFO", "HIFOALL":
            let (left, right) = (lhs.cost?.quantity ?? .zero, rhs.cost?.quantity ?? .zero)
            return left == right ? older() : left > right
        default: return older()
        }
    }

    /// Whether `taking`, the lots a posting takes from `holding` by a global
    /// method, FIFOALL, LIFOALL, HIFOALL or AVERAGEALL, which takes the
    /// oldest first, are the ones that method would take from every
    /// account's lots of the commodity together, or else reports the account
    /// holding lots it would take first. A selector narrows the lots of
    /// every account alike: hledger 2.0 still wants the first of the lots
    /// it names. Units of a lot taken here that another account holds as
    /// well, a part of it moved there, come no earlier than it.
    private mutating func isFirstEverywhere(
        _ taking: [HeldLot], of holding: Holding, selector: CostBasis?, _ entry: Transaction, _ index: Int,
    ) -> Bool {
        let method = method(of: holding)
        guard method.hasSuffix("ALL"), let last = taking.last else { return true }
        let isShort = context.isLiability(holding.account)
        for (other, lots) in held where other.commodity == holding.commodity && other.account != holding.account {
            guard context.isLiability(other.account) == isShort else { continue }
            for lot in lots where lot.quantity > 0 && Self.precedes(lot.basis, last.basis, by: method, entry.date) {
                guard selector.map({ Self.matches($0, pooledBasis(of: lot, in: other)) }) ?? true,
                      !taking.contains(where: { $0.basis.date == lot.basis.date && $0.basis.label == lot.basis.label })
                else { continue }
                fail(.globalMethodOrder, "\(method): lot(s) on other account(s) have higher priority than the lots "
                    + "in \(holding.account)", in: entry, at: index)
                return false
            }
        }
        return true
    }

    /// Whether `selector` names `lot`: the same date and label where it
    /// writes them, and a cost that the lot's rounds to, half to even, at
    /// the places the selector writes it with, or that rounds to the lot's
    /// at the places the lot's was written with. hledger 2.0 matches both
    /// ways: `{$50.5}` names a lot bought `@ $50`, and `{$50}` one bought
    /// `@ $50.4`, but not one bought `@ $50.0`.
    static func matches(_ selector: CostBasis, _ lot: CostBasis) -> Bool {
        if let date = selector.date, date != lot.date { return false }
        if let label = selector.label, label != lot.label { return false }
        guard let cost = selector.cost else { return true }
        guard let lotCost = lot.cost, lotCost.commodity == cost.commodity else { return false }
        return rounded(lotCost.quantity, selector.places ?? places(of: cost.quantity)) == cost.quantity
            || rounded(cost.quantity, lot.places ?? places(of: lotCost.quantity)) == lotCost.quantity
    }

    /// The lot `held` of `holding` as a selector names it: at the cost of
    /// its AVERAGE pool, where it is in one, which every lot of the pool
    /// shares, whatever it was bought at.
    private mutating func pooledBasis(of held: HeldLot, in holding: Holding) -> CostBasis {
        guard let key = poolKey(of: holding), let pool = pools[key] else { return held.basis }
        return CostBasis(date: held.basis.date, label: held.basis.label, cost: pool.unitCost)
    }

    /// The pool the lots of `holding` share a cost in, when its method is
    /// AVERAGE, one pool per account, or AVERAGEALL, one per commodity, the
    /// short lots of liabilities apart from the long ones.
    mutating func poolKey(of holding: Holding) -> Holding? {
        switch method(of: holding) {
        case "AVERAGE": holding
        case "AVERAGEALL":
            Holding(account: context.isLiability(holding.account) ? "-" : "", commodity: holding.commodity)
        default: nil
        }
    }

    /// `value` rounded half to even to `places` decimal places.
    static func rounded(_ value: Decimal, _ places: Int) -> Decimal {
        var (input, output) = (value, Decimal())
        NSDecimalRound(&output, &input, places, .bankers)
        return output
    }

    /// `value` divided by `divisor`. Foundation divides by a number of many
    /// digits, such as 0.123456789012345678 units, to as few as 25 digits,
    /// so what the quotient leaves of `value` is divided as well.
    static func quotient(_ value: Decimal, _ divisor: Decimal) -> Decimal {
        let quotient = value / divisor
        return quotient + (value - quotient * divisor) / divisor
    }

    /// The decimal places that keep 32 significant digits of a number as
    /// large as `value`. A `Decimal` holds 38, but one multiplied out of a
    /// quotient of that many may be off from the 34th on, and what is summed
    /// from several a digit sooner. A number written with 32 digits or fewer
    /// is kept whole, however large or small.
    static func significantPlaces(of value: Decimal) -> Int {
        32 - value.significand.description.count - value.exponent
    }

    /// Whether a unit cost was divided out of a total and did not come out
    /// even: `{{$10}}` for three units. Such a cost has more than
    /// twenty places and thirty digits or so, where one written with as many
    /// places, `$0.000000000000000000001` for a unit traded by the
    /// quintillion, has few digits.
    static func isQuotient(_ unitCost: Amount) -> Bool {
        places(of: unitCost.quantity) > 20 && unitCost.quantity.significand.description.count > 24
    }

    /// What `quantity` of `whole` units costing `cost` in all, `unit` each,
    /// cost: the units at that cost, where it is no quotient
    /// (`isQuotient(_:)`), and otherwise their share of the total, to twenty
    /// places. A third of $100 repeats past the 38 digits a `Decimal` holds,
    /// and the rest of the lot, what is left once it is taken away, would be
    /// rounded again, so the costs of a lot sold off in parts, and the gains they
    /// realise, would not add up to its cost. Twenty places leave every
    /// share and every rest exact, as hledger 2.0 keeps them, but for a cost
    /// so large that a `Decimal` holds fewer.
    static func share(of cost: Amount, at unit: Amount?, _ quantity: Decimal, of whole: Decimal) -> Amount {
        if let unit, unit.commodity == cost.commodity, !isQuotient(unit) { return unit * quantity }
        let places = min(20, significantPlaces(of: cost.quantity))
        let share = rounded(quotient(cost.quantity * quantity, whole), places)
        return Amount(quantity: share, commodity: cost.commodity, commodityIsPrefix: cost.commodityIsPrefix)
    }

    /// The decimal places `value` needs.
    static func places(of value: Decimal) -> Int {
        max(0, -value.exponent)
    }
}
