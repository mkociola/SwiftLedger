import Foundation

extension LotEngine {
    /// Moves the lots of every posting that transfers the commodity of the
    /// posting at `index`, once the entry's walk reaches the first of them,
    /// as hledger 2.0 moves them: all at once, so that a sale written after
    /// it may take units the transfer brought in, and one written before it
    /// none. The sources, and the destinations, are gone through by the lot
    /// they write, those writing none first, so that a lot named on both
    /// sides goes from the one to the other.
    ///
    /// A posting of the commodity that failed holds back what its transfers
    /// took, but for an acquisition, which says nothing about the lots they
    /// move. What fails in another commodity holds back nothing here.
    mutating func transfer(
        _ index: Int, of postings: [Posting], in entry: Transaction, _ moves: inout Moves,
        into out: inout [[Posting]],
    ) {
        let (commodity, types) = (postings[index].amount.commodity, moves.types)
        guard moves.destinations[commodity] == nil else { return }
        let group = types.keys.filter { postings[$0].amount.commodity == commodity }.sorted { lhs, rhs in
            let (left, right) = (postings[lhs].costBasis, postings[rhs].costBasis)
            return Self.writes(left, before: right)
                || !Self.writes(right, before: left) && moves.fees.precedes(lhs, rhs)
        }
        moves.destinations[commodity] = group.filter { types[$0] == .transferTo }
        for source in group where types[source] == .transferFrom {
            out[source] = transferFrom(source, of: postings, in: entry, into: &moves)
        }
        let isBroken = failures[moves.before...].contains { failure in
            guard let failed = failure.postingIndex else { return false }
            return postings[failed].amount.commodity == commodity && types[failed] != .acquire
        }
        if !isBroken { deliver(commodity, of: moves, postings, in: entry, into: &out) }
    }

    /// Whether a transfer goes through a posting writing the lot `lhs`
    /// before one writing `rhs`: by date, label and cost, a part left out
    /// before any written.
    private static func writes(_ lhs: CostBasis?, before rhs: CostBasis?) -> Bool {
        func precedes<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> Bool? {
            if lhs == rhs { return nil }
            guard let lhs, let rhs else { return lhs == nil }
            return lhs < rhs
        }
        return precedes(lhs?.date, rhs?.date) ?? precedes(lhs?.label, rhs?.label)
            ?? precedes(lhs?.cost?.commodity, rhs?.cost?.commodity)
            ?? precedes(lhs?.cost?.quantity, rhs?.cost?.quantity) ?? false
    }

    /// The posting at `index`, which sends units to other accounts, as
    /// hledger 2.0 reads it: one posting per lot it takes from. What it
    /// takes is kept in `moves` for the postings receiving it (`deliver`).
    /// One that writes a price takes nothing, which `deliver` reports.
    private mutating func transferFrom(
        _ index: Int, of postings: [Posting], in entry: Transaction, into moves: inout Moves,
    ) -> [Posting] {
        let source = postings[index]
        guard entry.postings[index].price == nil else {
            moves.sources[source.amount.commodity, default: []].append(index)
            return [source]
        }
        guard let parts = take(source, for: "transfer", entry, index) else { return [source] }
        moves.taken[index] = parts
        moves.sources[source.amount.commodity, default: []].append(index)
        let isFee = moves.fees.indices.contains(index)
        return split(source, into: parts, as: .transferFrom, generated: isFee)
    }

    /// Hands the lots of `commodity` the entry's transfers took
    /// (`transferFrom`) to the postings that receive them: in the order they were
    /// taken, to each destination in turn, split per lot. Those of a fee
    /// that has a price move at that price, on both sides.
    /// The lots keep their date, label and cost; a destination may write
    /// them, and has to write them as they are. Where equity sends them they
    /// are opened in the order the entry writes them, which numbers them.
    private mutating func deliver(
        _ commodity: String, of moves: Moves, _ postings: [Posting], in entry: Transaction,
        into out: inout [[Posting]],
    ) {
        let into = moves.destinations[commodity] ?? []
        let total = { (indices: [Int]) in indices.reduce(Decimal.zero) { $0 + abs(postings[$1].amount.quantity) } }
        let equity = postings.filter { context.type(of: $0)?.base == .equity }
        guard let sources = moves.sources[commodity], let first = sources.first else {
            guard !equity.isEmpty else {
                fail(.mismatchedTransfer, "transfer-to posting for \(commodity) has no matching transfer-from posting",
                     in: entry, at: into.min())
                return
            }
            for index in into.sorted(by: moves.fees.precedes) {
                out[index] = [open(index, of: postings, in: entry)]
            }
            return
        }
        let (sent, received) = (total(sources), total(into))
        if into.isEmpty {
            // A closing entry hands its lots to equity, and no account of
            // the entry receives them. hledger 2.0 asks only that equity
            // moves some, either way.
            guard postings[first].costBasis == nil || !equity.contains(where: { other in
                other.kind == .real && other.amount.commodity == commodity && other.amount.quantity != 0
            }) else { return }
            fail(.mismatchedTransfer, "transfer-from posting for \(commodity) has no matching transfer-to posting",
                 in: entry, at: first)
        } else if sent != received {
            fail(.mismatchedTransfer, "Mismatched transfer quantities for lot-tracked commodity \(commodity): "
                + "\(shown(sent, places: writtenPlaces(of: sources, in: entry))) "
                + "transferred out but \(shown(received, places: writtenPlaces(of: into, in: entry))) received.",
                in: entry)
        } else if let priced = (sources + into).first(where: { entry.postings[$0].price != nil }) {
            // hledger 2.0 compares a lot's two costs before it knows the
            // posting for a transfer.
            into.forEach { checkedCost(at: $0, in: entry) }
            fail(.pricedTransfer, "lot transfers should have no transacted price", in: entry, at: priced)
        } else {
            var queue = sources.flatMap { source in
                (moves.taken[source] ?? []).map { part in
                    var part = part
                    part.price = moves.fees.indices.contains(source) ? postings[source].price : nil
                    return part
                }
            }
            for index in into {
                out[index] = receive(index, from: &queue, of: postings, in: entry)
            }
        }
    }

    /// The destination at `index`, taking its units off the front of
    /// `queue`, the lots its transfer sends.
    private mutating func receive(
        _ index: Int, from queue: inout [Part], of postings: [Posting], in entry: Transaction,
    ) -> [Posting] {
        let posting = postings[index]
        let holding = Holding(account: posting.accountName, commodity: posting.amount.commodity)
        var (remaining, pieces) = (posting.amount.quantity, [Part]())
        while remaining > 0, var part = queue.first {
            var piece = part
            if part.quantity > remaining {
                piece.quantity = remaining
                piece.cost = part.cost.map { Self.share(of: $0, at: part.basis.cost, remaining, of: part.quantity) }
                part.quantity -= remaining
                if let cost = part.cost, let taken = piece.cost { part.cost = cost - taken }
                queue[0] = part
            } else {
                queue.removeFirst()
            }
            remaining -= piece.quantity
            pieces.append(piece)
        }
        if let written = posting.costBasis, let piece = pieces.first(where: { !keeps(written, $0, holding) }) {
            fail(.transferChangesLot, "Destination lot info \(text(written)) does not match the source lot "
                + "\(text(piece.basis)).", in: entry, at: index)
            return [posting]
        }
        guard !refusesAverage(pieces.compactMap(\.cost), into: holding, entry, nil) else { return [posting] }
        for index in pieces.indices {
            pieces[index].isPooled = poolKey(of: holding) != nil
            hold(pieces[index], in: holding)
        }
        return zip(split(posting, into: pieces, as: .transferTo), pieces).map { split, piece in
            var split = split
            split.price = piece.price
            return split
        }
    }

    /// Adds the units of `part` to what `holding` holds: to the units it
    /// holds of that lot already, where it went away and came back, so that
    /// one lot is taken from as one, as hledger 2.0 takes it, or else as a
    /// lot of its own, and to its AVERAGE pool, if it has one.
    ///
    /// A pool averages one commodity. The units of a failed transfer that
    /// come back (`rejoinFees(_:into:of:from:)`) after the entry bought
    /// others for another commodity find a pool they cannot join. They are
    /// left out, of the lots held as of the pool, the entry being reported
    /// already.
    mutating func hold(_ part: Part, in holding: Holding) {
        if let key = poolKey(of: holding), let cost = part.cost {
            if let pool = pools[key], pool.cost.commodity != cost.commodity { return }
            let added = Pool(quantity: part.quantity, cost: cost, unitCost: part.basis.cost)
            pools[key] = pools[key]?.adding(added) ?? added
        }
        let places = Self.places(of: part.quantity)
        guard let index = held[holding]?.firstIndex(where: { $0.basis.isSameLot(as: part.basis) }),
              var same = held[holding]?[index]
        else {
            let lot = HeldLot(basis: part.basis, quantity: part.quantity, cost: part.cost, places: places)
            held[holding, default: []].append(lot)
            return
        }
        same.quantity += part.quantity
        same.places = max(same.places, places)
        same.cost = same.cost.flatMap { cost in part.cost.map { cost + $0 } }
        held[holding]?[index] = same
    }

    /// Whether the lot `written` on a destination is the lot `part` came
    /// from: the same date and label where it writes them, and the same
    /// cost, unless the destination pools its cost, which it then sets.
    private mutating func keeps(_ written: CostBasis, _ part: Part, _ holding: Holding) -> Bool {
        let pooled = poolKey(of: holding) != nil
        let selector = CostBasis(date: written.date, label: written.label, cost: pooled ? nil : written.cost)
        var named = selector
        named.places = written.places
        return Self.matches(named, part.basis)
    }

    /// The destination at `index`, receiving units no posting of the entry
    /// sends, from equity, as an opening entry does: a new lot, of the lot
    /// it writes, which has to say what the units cost.
    private mutating func open(_ index: Int, of postings: [Posting], in entry: Transaction) -> Posting {
        var posting = postings[index]
        guard let written = posting.costBasis,
              let cost = written.cost
              ?? posting.price.map({ $0.cost(of: posting.amount.quantity) / posting.amount.quantity })
        else {
            fail(.noAcquisitionCost, noCost(posting), in: entry, at: index)
            return posting
        }
        let quantity = abs(posting.amount.quantity)
        var basis = CostBasis(date: written.date ?? entry.date, label: written.label, cost: cost)
        // The places the cost was written with decide which selectors name
        // the lot (`matches`), as they do for a lot bought.
        basis.places = written.places
        let total = written.total(of: quantity) ?? cost * quantity
        guard let lot = newLot(basis, costing: total, for: posting, entry, index, isOpening: true) else {
            return posting
        }
        posting.costBasis = lot.basis
        posting.lotReading = LotReading(type: .transferTo, isPooled: lot.isPooled)
        return posting
    }
}
