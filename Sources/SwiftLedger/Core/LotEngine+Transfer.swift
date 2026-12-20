import Foundation

extension LotEngine {
    /// The fees taken out of each transfer, by the index of the posting
    /// they are taken from.
    ///
    /// hledger 2.0 reads a transfer whose accounts receive less than its
    /// source sends, the rest going to postings of the commodity in no
    /// asset or liability account, an expense say, as paying those units
    /// away: they are disposed of first, out of the source, each fee at its
    /// own price, and only the rest is transferred. A fee of as many units
    /// as one of the postings receiving them is no fee to hledger 2.0,
    /// which reports the transfer mismatched instead. With several sources,
    /// each fee is the whole of a source sending as many units, and the
    /// transfer is mismatched where one is not.
    mutating func fees(of types: [Int: LotPostingType], in postings: [Posting]) -> [Int: [Int]] {
        var fees: [Int: [Int]] = [:]
        let sources = types.keys.sorted().filter { types[$0] == .transferFrom && postings[$0].price == nil }
        for commodity in Set(sources.map { postings[$0].amount.commodity }) {
            let from = sources.filter { postings[$0].amount.commodity == commodity }
            let sent = from.reduce(Decimal.zero) { $0 - postings[$1].amount.quantity }
            let into = types.keys.filter { types[$0] == .transferTo && postings[$0].amount.commodity == commodity }
            let received = into.reduce(Decimal.zero) { $0 + postings[$1].amount.quantity }
            let paid = paid(commodity, in: postings)
            let fee = paid.reduce(Decimal.zero) { $0 + postings[$1].amount.quantity }
            guard received > 0, fee > 0, sent - received == fee, !paid.contains(where: { fee in
                into.contains { postings[$0].amount.quantity == postings[fee].amount.quantity }
            }) else { continue }
            guard from.count > 1 else {
                if let source = from.first, -postings[source].amount.quantity >= fee { fees[source] = paid }
                continue
            }
            var unpaired = from
            let pairs = paid.compactMap { fee in
                unpaired.firstIndex { -postings[$0].amount.quantity == postings[fee].amount.quantity }
                    .map { (unpaired.remove(at: $0), fee) }
            }
            guard pairs.count == paid.count else { continue }
            for (source, fee) in pairs {
                fees[source, default: []].append(fee)
            }
        }
        return fees
    }

    /// The postings of `postings` that a transfer of `commodity` may pay
    /// as fees: real ones receiving it in no asset or liability account.
    private mutating func paid(_ commodity: String, in postings: [Posting]) -> [Int] {
        postings.indices.filter { index in
            let posting = postings[index]
            return posting.kind == .real && posting.amount.commodity == commodity && posting.amount.quantity > 0
                && !isTracked(posting) && ![.asset, .liability].contains(context.type(of: posting)?.base)
        }
    }

    /// The posting at `index`, which sends units to other accounts, as
    /// hledger 2.0 reads it: the fees at `fees` disposed of first, out of
    /// its lots, each a posting of its own, and then the rest, one posting
    /// per lot it takes from. What it takes is kept in `moves` for the
    /// postings receiving it (`deliver`).
    ///
    /// A source that cannot take what it sends takes nothing, its fees
    /// included: the lots its fees took are put back, so that the posting
    /// left as written still holds them for the entries after it.
    mutating func transferFrom(
        _ index: Int, fees: [Int], of postings: [Posting], in entry: Transaction, into moves: inout Moves,
    ) -> [Posting] {
        var source = postings[index]
        var out: [Posting] = []
        let before = (held, pools, moves)
        func unchanged() -> [Posting] {
            (held, pools, moves) = before
            return [postings[index]]
        }
        for fee in fees {
            let units = postings[fee].amount.quantity
            var portion = source
            let written = source.amount
            portion.amount = Amount(
                quantity: -units, commodity: written.commodity, commodityIsPrefix: written.commodityIsPrefix,
            )
            portion.price = postings[fee].price.map { .perUnit($0.cost(of: units) / units) }
            portion.balanceAssertion = nil
            guard let parts = take(portion, for: "disposal", entry, index) else { return unchanged() }
            let isInKind = portion.price == nil && !isBudgeted(portion, in: postings)
            let disposal = Disposal(posting: portion, index: index, parts: parts, isInKind: isInKind)
            moves.disposals.append(disposal)
            // A source the fee takes whole is the disposal its line wrote.
            let isWhole = source.amount.quantity == -units
            out += split(portion, into: parts, as: .dispose, generated: !isWhole)
            source.amount += Amount(quantity: units, commodity: source.amount.commodity)
        }
        guard !source.amount.isZero || fees.isEmpty else { return out }
        guard let parts = take(source, for: "transfer", entry, index) else { return unchanged() }
        moves.moved[source.amount.commodity, default: []] += parts
        moves.sources[source.amount.commodity, default: []].append(index)
        return out + split(source, into: parts, as: .transferFrom)
    }

    /// Hands the lots the entry's transfers took (`transferFrom`) to the
    /// postings at `destinations`, which receive them: in the order they
    /// were taken, to each destination in posting order, split per lot.
    /// The lots keep their date, label and cost; a destination may write
    /// them, and has to write them as they are.
    mutating func deliver(
        _ moves: Moves, to destinations: [Int], of postings: [Posting], in entry: Transaction,
        into out: inout [[Posting]],
    ) {
        var commodities = moves.sources.keys.sorted()
        for commodity in destinations.map({ postings[$0].amount.commodity }) where !commodities.contains(commodity) {
            commodities.append(commodity)
        }
        for commodity in commodities {
            var into = destinations.filter { postings[$0].amount.commodity == commodity }
            if let sources = moves.sources[commodity], !sources.contains(where: { postings[$0].costBasis != nil }) {
                // The failure holds back this commodity's transfer alone, as
                // `process(_:)` holds back the failed commodities'.
                guard spread(&into, of: postings, in: entry) else { continue }
            }
            let sent = (moves.moved[commodity] ?? []).reduce(Decimal.zero) { $0 + $1.quantity }
            let received = into.reduce(Decimal.zero) { $0 + postings[$1].amount.quantity }
            if moves.sources[commodity] == nil {
                for index in into {
                    out[index] = [open(index, of: postings, in: entry)]
                }
            } else if into.isEmpty {
                guard let source = moves.sources[commodity]?.first,
                      !equityTakes(commodity, from: postings[source], in: postings) else { continue }
                fail(.mismatchedTransfer, "transfer-from posting for \(commodity) has no matching transfer-to posting",
                     in: entry, at: source)
            } else if sent != received {
                // hledger 2.0 shows what was sent at the places its sources
                // write, or, beside a fee of as many units as are received
                // (`fees(of:in:)`), at the most any posting of the transfer
                // writes. What was received is shown at the destinations'.
                let sources = moves.sources[commodity] ?? []
                let fees = paid(commodity, in: postings)
                let isFee = !fees.isEmpty && fees.reduce(Decimal.zero) { $0 + postings[$1].amount.quantity } == received
                let all = sources + (isFee ? fees + into : [])
                fail(.mismatchedTransfer, "Mismatched transfer quantities for lot-tracked commodity \(commodity): "
                    + "\(shown(sent, places: writtenPlaces(of: all, in: entry))) "
                    + "transferred out but \(shown(received, places: writtenPlaces(of: into, in: entry))) received.",
                    in: entry)
            } else {
                var queue = moves.moved[commodity] ?? []
                for index in into {
                    out[index] = receive(index, from: &queue, of: postings, in: entry)
                }
            }
        }
    }

    /// Drops from `into`, the destinations of a transfer whose sources name
    /// no lot, each posting the entry leaves out an amount of that also
    /// takes another commodity. hledger 2.0 reads such a line as one
    /// posting of several commodities: as a disposal where one of them is
    /// negative, so that the transfer misses it, and otherwise as a
    /// destination, which fails here, returning `false`.
    private mutating func spread(_ into: inout [Int], of postings: [Posting], in entry: Transaction) -> Bool {
        for index in into where postings[index].isElided {
            let line = postings.filter { other in
                other.isElided && other.kind == postings[index].kind && other.accountName == postings[index].accountName
            }
            guard line.count > 1 else { continue }
            if line.contains(where: { $0.amount.quantity < 0 }) {
                into.removeAll { $0 == index }
                continue
            }
            let amounts = line.map(\.amount).sorted {
                $0.commodity.unicodeScalars.lexicographicallyPrecedes($1.commodity.unicodeScalars)
            }
            fail(.mismatchedTransfer, "This transfer-to posting has amounts in several commodities "
                + "(\(amounts.map { shown($0) }.joined(separator: ", "))).", in: entry, at: index)
            return false
        }
        return true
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
                piece.cost = part.cost.map { Self.share(of: $0, remaining, of: part.quantity) }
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
        let key = poolKey(of: holding)
        for index in pieces.indices {
            pieces[index].isPooled = key != nil
            let piece = pieces[index]
            let places = Self.places(of: piece.quantity)
            hold(HeldLot(basis: piece.basis, quantity: piece.quantity, cost: piece.cost, places: places), in: holding)
            if let key, let cost = piece.cost {
                pools[key] = pools[key].map { Pool(quantity: $0.quantity + piece.quantity, cost: $0.cost + cost) }
                    ?? Pool(quantity: piece.quantity, cost: cost)
            }
        }
        return split(posting, into: pieces, as: .transferTo)
    }

    /// Adds `lot` to what `holding` holds: to the units it holds of that lot
    /// already, where it went away and came back, so that one lot is taken
    /// from as one, as hledger 2.0 takes it, or else as a lot of its own.
    private mutating func hold(_ lot: HeldLot, in holding: Holding) {
        guard let index = held[holding]?.firstIndex(where: { $0.basis.isSameLot(as: lot.basis) }),
              var same = held[holding]?[index]
        else {
            held[holding, default: []].append(lot)
            return
        }
        same.quantity += lot.quantity
        same.places = max(same.places, lot.places)
        same.cost = same.cost.flatMap { cost in lot.cost.map { cost + $0 } }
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

    /// Whether equity takes the units the transfer at `source` sends, as a
    /// closing entry hands lots to equity, so that they are received by no
    /// account of the entry.
    private mutating func equityTakes(_ commodity: String, from source: Posting, in postings: [Posting]) -> Bool {
        source.costBasis != nil && postings.contains { other in
            other.kind == .real && other.amount.commodity == commodity && other.amount.quantity > 0
                && context.type(of: other)?.base == .equity
        }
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
