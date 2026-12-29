import Foundation

extension LotEngine {
    /// Units one posting took from one lot, or that one transfer moved: the
    /// lot as the posting names it, the units, what they cost in all, and
    /// whether the lot is in an AVERAGE pool (`LotReading.isPooled`).
    struct Part {
        var basis: CostBasis
        var quantity: Decimal
        var cost: Amount?
        var isPooled: Bool
    }

    /// What one disposal took: the posting, as priced, where it stands in
    /// its entry, the lots it took from, and whether it gives its units
    /// away in kind, which realises no gain.
    struct Disposal {
        var posting: Posting
        var index: Int
        var parts: [Part]
        var isInKind: Bool
    }

    /// What the postings of one entry took from lots, for the gain its
    /// disposals realise and for the lots its transfers deliver.
    struct Moves {
        /// The entry's gain postings, left out of what pays for a lot.
        var gains: [Int]
        /// The fee postings each transfer-from posting pays (`fees(of:in:)`).
        var fees: [Int: [Int]]
        var disposals: [Disposal] = []
        /// The lots the entry's transfers took, by commodity, and the
        /// postings that took them.
        var moved: [String: [Part]] = [:]
        var sources: [String: [Int]] = [:]
    }

    /// `entry` as hledger 2.0 reads it with lots tracked, or `nil` where
    /// that changes nothing. Its failures are added to `failures`.
    mutating func process(_ entry: Transaction) -> Transaction? {
        var entry = entry
        if entry.writtenDigits?.count != entry.postings.count { entry.writtenDigits = writtenDigits(of: entry) }
        var postings = withElidedBases(entry)
        var tracked = trackedPostings(postings)
        pricingBases(&postings, except: Set(tracked))
        // An entry whose lot postings are all untracked, in an expense or
        // an untyped account, still has its gain postings checked, against
        // the gain of nothing, as hledger 2.0 checks them.
        let gains = gainPostings(of: entry, tracked: tracked, in: postings)
        guard !tracked.isEmpty || !gains.isEmpty else {
            return postings == entry.postings ? nil : derived(entry, postings.map { [$0] })
        }
        let before = failures.count
        // Disposals are priced first, so that an acquisition beside them is
        // paid for by what they fetch.
        for index in tracked where context.reduces(postings[index]) && !isInKind(index, in: postings) {
            guard postings[index].price == nil else { continue }
            postings[index].price = inferredPrice(for: index, in: postings, of: entry, gains: gains)
        }
        var types = classify(tracked, in: postings, hiding: hiddenLegs(tracked, in: postings))
        let lines = readLines(&tracked, &types, in: postings, of: entry)
        if let index = tracked.first(where: { types[$0] == nil }) {
            fail(.unclassified, "\(postings[index].amount.commodity) is declared lotful (commodity lots: tag) but "
                + "this posting was not classified as acquire, dispose, or transfer.", in: entry, at: index)
            return derived(entry, postings.map { [$0] })
        }
        var out = postings.map { [$0] }
        var moves = Moves(gains: gains, fees: fees(of: types, in: postings))
        for index in tracked {
            guard let message = lines.failing[index] else {
                out[index] = move(index, as: types[index], postings, entry, &moves)
                continue
            }
            fail(.noLotAmount, message, in: entry, at: index)
        }
        let shared = tracked.filter { entry.postings[$0].price == nil && [.acquire, .dispose].contains(types[$0]) }
        pricingZeros(&out, beside: shared)
        // A failure holds back the transfers of its own commodity alone: the
        // others took their lots already, and would lose them otherwise.
        let failed = failures[before...]
        if !failed.contains(where: { $0.postingIndex == nil }) {
            let broken = Set(failed.compactMap { $0.postingIndex.map { postings[$0].amount.commodity } })
            var kept = moves
            for commodity in broken {
                (kept.moved[commodity], kept.sources[commodity]) = (nil, nil)
            }
            let destinations = tracked.filter {
                types[$0] == .transferTo && !broken.contains(postings[$0].amount.commodity)
            }
            deliver(kept, to: destinations, of: postings, in: entry, into: &out)
        }
        // An entry that failed realises no gain. A line joins only once
        // every failure of the entry is known, gains included.
        if failures.count != before { orderFailures(from: before) }
        let generated = failures.count == before ? realise(moves.disposals, gains: gains, in: entry, into: &out) : []
        let moved = lines.joined.filter { index, _ in !failures[before...].contains { $0.postingIndex == index } }
        let joined = join(moved, into: &out, types: types, of: postings, in: entry)
        return derived(entry, out, generated: generated, joined: joined)
    }

    /// Puts the failures of an entry, from `before` on, in the order
    /// hledger 2.0 meets them (`processTransaction`): a fee split off a
    /// transfer is disposed of first, then the transfers are checked to add
    /// up, and only then does it take any other lot, posting by posting.
    private mutating func orderFailures(from before: Int) {
        let staged = failures.indices[before...].map { offset in
            (feeFailures.contains(offset) ? 0 : failures[offset].kind == .mismatchedTransfer ? 1 : 2, offset)
        }
        failures[before...] = ArraySlice(staged.sorted { $0 < $1 }.map { failures[$0.1] })
    }

    /// The posting at `index` as its type moves lots, in posting order.
    private mutating func move(
        _ index: Int, as type: LotPostingType?, _ postings: [Posting], _ entry: Transaction, _ moves: inout Moves,
    ) -> [Posting] {
        switch type {
        case .dispose: dispose(index, of: postings, in: entry, into: &moves)
        case .transferFrom: transferFrom(index, fees: moves.fees[index] ?? [], of: postings, in: entry, into: &moves)
        case .acquire: [acquire(index, of: postings, in: entry, gains: moves.gains)]
        default: [postings[index]]
        }
    }

    /// `entry` with `postings`, what each posting its file writes was read
    /// as, and the gain postings `generated`, in place of the ones its file
    /// writes, which it keeps to be compared and written by. Each derived
    /// posting knows the written one it comes from (`LotOrigin`), and the
    /// amount a line of several moved (`join`) knows the line's others too.
    private func derived(
        _ entry: Transaction, _ postings: [[Posting]], generated: [Posting] = [],
        joined: [Int: ClosedRange<Int>] = [:],
    ) -> Transaction {
        var copy = entry
        copy.writtenPostings = entry.postings
        copy.postings = postings.enumerated().flatMap { index, pieces in
            let line = joined[index] ?? index ... index
            let origin = LotOrigin(
                posting: entry.postings[index], index: index, count: pieces.count,
                before: Array(entry.postings[line.lowerBound ..< index]),
                after: Array(entry.postings[index ... line.upperBound].dropFirst()),
            )
            return pieces.map { piece in
                var piece = piece
                piece.lotReading = piece.lotReading ?? LotReading()
                piece.lotReading?.origin = origin
                return piece
            }
        } + generated
        copy.writtenDigits = nil
        return copy
    }

    /// The digits a file writes the numbers of `entry`, one built in code,
    /// with: at least its commodity's style in the file the entry is in, as
    /// `JournalSerializer` writes it, so that a lot is costed and a gain
    /// checked at the places the file will hold, as they will be once it is
    /// read again. A price read from a file is written back at the places
    /// it had there, and a line the file writes with no amount holds none.
    private func writtenDigits(of entry: Transaction) -> [WrittenDigits] {
        let formats = (journal.file(holding: .transaction(entry)) ?? journal).commodityFormats
        let digits = { (amount: Amount) in
            max(formats[amount.commodity]?.fractionDigits ?? 0, Self.places(of: amount.quantity))
        }
        return entry.postings.map { posting in
            guard !posting.isElided, !posting.isElidedGain else { return WrittenDigits() }
            let price = posting.price.map { posting.priceDigits ?? digits($0.amount) }
            return WrittenDigits(amount: digits(posting.amount), price: price)
        }
    }

    /// The postings of `entry` with the lot of the lot posting an elided
    /// posting takes the other side of given to it as well, as hledger
    /// 2.0's balancing copies it: `-5 ABC {}` beside an elided `assets:cash`
    /// gives the cash `5 ABC {}`, a lot posting receiving the units. An
    /// expense, a revenue or equity receiving them tracks no lot, and keeps
    /// none, and nor does an account nothing types.
    private mutating func withElidedBases(_ entry: Transaction) -> [Posting] {
        var postings = entry.postings
        for index in postings.indices where postings[index].isElided {
            var posting = postings[index]
            // Nor does an equity account, though one writing its lot is
            // tracked: the opening entry it sits in opens the lot from the
            // basis alone. And nor does an account nothing types, which
            // hledger 2.0 leaves out of the lots.
            let base = context.type(of: posting)?.base
            guard posting.costBasis == nil, posting.balanceAssertion == nil, base != nil, base != .equity
            else { continue }
            // A lot costed in its own commodity, `15 X {1 X}`, is paid
            // for by the elided line, which takes no lot.
            let lots = postings.filter { other in
                other.kind == posting.kind && other.costBasis != nil
                    && other.costBasis?.cost?.commodity != other.amount.commodity
                    && other.amount.commodity == posting.amount.commodity
                    && (other.amount.quantity < 0) != (posting.amount.quantity < 0)
            }
            // The units the elided line takes are the lot postings' only
            // when they add up to them: beside `10 USD {$3}` paid in dollars
            // and a bare `5 USD`, the elided `-5 USD` is the bare one's.
            guard lots.reduce(Decimal.zero, { $0 + $1.amount.quantity }) == -posting.amount.quantity else { continue }
            posting.costBasis = lots.first?.costBasis
            if isTracked(posting) { postings[index] = posting }
        }
        return postings
    }

    /// The postings of an entry that move lots: its tracked lot postings,
    /// and a bare asset posting receiving a commodity no line declares
    /// lotful from an asset posting that names its lot, which hledger 2.0
    /// reads as the transfer's destination rather than leave it out.
    private mutating func trackedPostings(_ postings: [Posting]) -> [Int] {
        let tracked = postings.indices.filter { isTracked(postings[$0]) }
        let sent = Set(tracked.filter { index in
            postings[index].costBasis != nil && postings[index].amount.quantity < 0
                && !context.isLiability(postings[index].accountName)
        }.map { postings[$0].amount.commodity })
        guard !sent.isEmpty else { return tracked }
        return postings.indices.filter { index in
            let posting = postings[index]
            return tracked.contains(index) || posting.kind == .real && posting.amount.quantity > 0
                && posting.costBasis == nil && posting.price == nil && sent.contains(posting.amount.commodity)
                && !context.lotCommodities.contains(posting.amount.commodity)
                && !context.isLiability(posting.accountName)
                && ![.expense, .revenue, .equity].contains(context.type(of: posting)?.base)
        }
    }

    /// Whether `posting` moves units in lots: a lot posting
    /// (`LotContext.isLotPosting(_:)`) that moves some, to an account that
    /// is no expense or revenue, which hledger 2.0 leaves unclassified. In
    /// equity only one that writes its lot does: a closing entry's bare
    /// units there are none of the lots'.
    mutating func isTracked(_ posting: Posting) -> Bool {
        guard posting.kind == .real, posting.amount.quantity != 0, context.isLotPosting(posting) else { return false }
        let base = context.type(of: posting)?.base
        return base == .equity ? posting.costBasis != nil : ![.expense, .revenue].contains(base)
    }

    /// The gain postings of `entry`: the ones its balance leaves out, or,
    /// where a lot posting takes from lots that realise no gain the
    /// balance leaves out, its postings to a Gain account, which hledger
    /// 2.0 still checks against the gain of nothing. Not where only an
    /// elided line takes from lots: hledger 2.0 picks the gain postings by
    /// the amounts the file writes, before it fills that line
    /// (`LotContext.gains(in:balances:)`), and checks none of them then. An
    /// entry built in code counts a line as elided only while it is written
    /// so (`TransactionBalancing.asRebuilt(_:lots:)`).
    private mutating func gainPostings(of entry: Transaction, tracked: [Int], in postings: [Posting]) -> [Int] {
        let read = entry.sourceText == nil
            ? TransactionBalancing.asRebuilt(entry.postings, lots: context) : entry.postings
        let gains = TransactionBalancing.gains(in: read, written: entry.writtenDigits, lots: &context)
        guard gains.isEmpty, tracked.contains(where: { !read[$0].isElided && context.reduces(postings[$0]) })
        else { return gains }
        return postings.indices.filter { index in
            postings[index].kind == .real && !context.isLotPosting(postings[index])
                && context.type(of: postings[index]) == .gain
        }
    }

    /// Gives each posting of `postings` outside `tracked` that adds to a lot
    /// with no price of its own the lot's cost as its price, as hledger 2.0
    /// shows it: a virtual posting's, or an expense's. Not where a tracked
    /// posting moves exactly as many units the other way, `1 ABC {$5}` on a
    /// budget line beside the sale of one: hledger 2.0 shows no price there.
    private func pricingBases(_ postings: inout [Posting], except tracked: Set<Int>) {
        for index in postings.indices where !tracked.contains(index) && postings[index].price == nil {
            let amount = postings[index].amount
            guard !tracked.contains(where: { postings[$0].amount == amount.negated }) else { continue }
            postings[index].price = postings[index].basisPrice(isLiability: false)
        }
    }

    /// The zeros of `out` in the commodity of an acquisition or a disposal
    /// at `shared` priced by the entry's payment, priced as it is, as
    /// hledger 2.0 shares the payment with them: `0 ABC` beside a bare
    /// `10 ABC` and `$-500` is `0 ABC @ $50`. Beside a transfer a zero has
    /// no price.
    private func pricingZeros(_ out: inout [[Posting]], beside shared: [Int]) {
        let priced = shared.compactMap { out[$0].first }
        for index in out.indices where out[index].count == 1 {
            let zero = out[index][0]
            guard zero.kind == .real, zero.amount.quantity == 0, zero.price == nil, zero.costBasis == nil,
                  let price = priced.first(where: { $0.amount.commodity == zero.amount.commodity })?.price,
                  case .perUnit = price else { continue }
            out[index][0].price = price
        }
    }

    /// Whether the disposal at `index` gives its units away in kind: it has
    /// no price, and an account that keeps no lots, an expense, a revenue,
    /// equity or an account out of lot tracking, receives units of the same
    /// commodity. A liability receiving them is no such account: hledger
    /// 2.0 wants a price then, and where it is budgeted (`isBudgeted`).
    mutating func isInKind(_ index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        guard posting.price == nil, !isBudgeted(posting, in: postings) else { return false }
        return postings.contains { other in
            other.kind == .real && other.amount.commodity == posting.amount.commodity
                && (other.amount.quantity < 0) != (posting.amount.quantity < 0) && other.amount.quantity != 0
                && !isTracked(other) && !context.isLiability(other.accountName)
        }
    }

    /// Whether `posting`, a disposal of `postings` that names its lot, `{}`
    /// included, has a virtual posting to an account that is no asset
    /// receive units of its commodity, a budget line, say. hledger 2.0 then
    /// wants a price for it, even where it gives its units away in kind.
    mutating func isBudgeted(_ posting: Posting, in postings: [Posting]) -> Bool {
        posting.costBasis != nil && postings.contains { other in
            other.kind != .real && other.amount.commodity == posting.amount.commodity && other.amount.quantity != 0
                && (other.amount.quantity < 0) != (posting.amount.quantity < 0)
                && context.type(of: other)?.base != .asset
        }
    }

    /// What the other postings of `postings` pay for, or fetch for, the lot
    /// posting at `index`, as its price: minus what they add up to at cost,
    /// the gains left out, when that is in one other commodity alone, as a
    /// total. Two postings of the commodity with no cost on the same side
    /// share what is paid by their units, at a price per unit, as hledger
    /// 2.0 prices them: `9 ABC` and `1 ABC` beside `-$500` at $50 each.
    ///
    /// The postings of the commodity are looked at with the prices `entry`
    /// writes, and not the ones this gave some of them already: the last of
    /// several would find the others priced, and take what they leave of the
    /// payment as a total of its own.
    mutating func inferredPrice(
        for index: Int, in postings: [Posting], of entry: Transaction, gains: [Int],
    ) -> PostingPrice? {
        let posting = postings[index]
        var priced = postings
        for other in priced.indices where priced[other].amount.commodity == posting.amount.commodity {
            priced[other].price = entry.postings[other].price
        }
        priced = context.balancing(priced)
        var sums: [String: Amount] = [:]
        var units = abs(posting.amount.quantity)
        var isShared = false
        for other in priced.indices where other != index && !gains.contains(other) && priced[other].kind == .real {
            let cost = priced[other].atCost
            guard cost.commodity != posting.amount.commodity else {
                // A zero beside it shares the payment too, as hledger 2.0
                // reads it, and takes nothing of it.
                if cost.quantity == 0 || (cost.quantity < 0) == (posting.amount.quantity < 0) {
                    units += abs(cost.quantity)
                    isShared = true
                }
                continue
            }
            sums[cost.commodity] = sums[cost.commodity].map { $0 + cost } ?? cost
        }
        let left = sums.values.filter { !$0.isZero }
        guard left.count == 1, let sum = left.first else { return nil }
        let paid = posting.amount.quantity < 0 ? sum : sum.negated
        return isShared ? .perUnit(paid / units) : .total(paid)
    }

    /// `posting`, which took `parts` from lots, as one posting per lot, each
    /// naming its lot, as hledger 2.0 splits it. A total price is spread
    /// over the parts, and a balance assertion stays on the last.
    func split(_ posting: Posting, into parts: [Part], as type: LotPostingType, generated: Bool = false) -> [Posting] {
        let sign: Decimal = posting.amount.quantity < 0 ? -1 : 1
        return parts.enumerated().map { offset, part in
            var split = posting
            split.costBasis = part.basis
            split.lotReading = LotReading(
                type: type, isGenerated: generated, isSplit: parts.count > 1, isPooled: part.isPooled,
            )
            guard parts.count > 1 else { return split }
            split.amount = Amount(
                quantity: sign * part.quantity, commodity: posting.amount.commodity,
                commodityIsPrefix: posting.amount.commodityIsPrefix,
            )
            if case let .total(total)? = posting.price {
                split.price = .perUnit(total / abs(posting.amount.quantity))
            }
            if offset < parts.count - 1 { split.balanceAssertion = nil }
            return split
        }
    }
}

extension Amount {
    static func += (lhs: inout Amount, rhs: Amount) {
        lhs = lhs + rhs
    }

    static func -= (lhs: inout Amount, rhs: Amount) {
        lhs = lhs - rhs
    }

    /// This amount divided among `quantity` units.
    static func / (lhs: Amount, rhs: Decimal) -> Amount {
        let quantity = LotEngine.quotient(lhs.quantity, rhs)
        return Amount(quantity: quantity, commodity: lhs.commodity, commodityIsPrefix: lhs.commodityIsPrefix)
    }
}
