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
        /// The price the source of a transfer moves the units at, which its
        /// destination shows: one of a fee alone has any.
        var price: PostingPrice?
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
        /// How each posting moves lots, and the failures before the entry.
        var types: [Int: LotPostingType]
        var before: Int
        /// The entry's gain postings, left out of what pays for a lot.
        var gains: [Int]
        /// The fees split off its sources (`splittingFees(_:of:by:)`).
        var fees: Fees
        var disposals: [Disposal] = []
        /// What each posting took, and which of them sent it on, by
        /// commodity.
        var taken: [Int: [Part]] = [:]
        var sources: [String: [Int]] = [:]
        /// The postings receiving them, by commodity already moved.
        var destinations: [String: [Int]] = [:]
    }

    /// `written` as hledger 2.0 reads it with lots tracked, or `nil` where
    /// that changes nothing. Its failures are added to `failures`.
    ///
    /// The entry is read in one pass of four steps. What it leaves unpriced
    /// is priced: a lot at the cost it writes, and, once the fees are split
    /// off the sources paying them, whatever the payment is for. Then each
    /// posting, a fee like any other, is read as an acquisition, a disposal
    /// or a side of a transfer (`classify(_:in:hiding:fees:)`), and only
    /// then moves its lots (`move(_:of:in:_:)`).
    mutating func process(_ written: Transaction) -> Transaction? {
        var entry = written
        if entry.writtenDigits?.count != entry.postings.count { entry.writtenDigits = writtenDigits(of: entry) }
        guard isBalanced(entry) else { return nil }
        var (postings, aside) = withElidedBases(entry)
        var priced = context.pricingBases(postings)
        let moving = trackedPostings(postings).filter { !aside.contains($0) }
        // What moves no lot shows the cost of the lot it writes as its price.
        let still = Set(postings.indices).subtracting(moving)
        still.forEach { postings[$0].price = priced[$0].price }
        // An entry whose lot postings are all untracked, in an expense or
        // an untyped account, still has its gain postings checked, against
        // the gain of nothing, as hledger 2.0 checks them.
        let gains = gainPostings(of: written, tracked: moving, in: postings)
        let before = failures.count
        let fees = splittingFees(&postings, of: &entry, by: &priced)
        guard pricingTraded(&postings, of: written, gains: gains) else {
            return derived(written, fees.rejoined(postings.map { [$0] }))
        }
        var tracked = trackedPostings(postings).filter { !aside.contains($0) }
        guard !tracked.isEmpty || !gains.isEmpty else {
            return postings == written.postings ? nil : derived(written, postings.map { [$0] })
        }
        // Disposals are priced first, so that an acquisition beside them is
        // paid for by what they fetch.
        pricePayments(for: tracked.filter { index in
            context.reduces(postings[index])
        }, of: &postings, in: entry, gains: gains)
        var types = classify(&tracked, in: postings, by: priced, fees: fees, aside: aside)
        let lines = readLines(&tracked, &types, in: Array(postings[..<fees.count]), of: entry)
        priceAcquisitions(tracked.filter { types[$0] == .acquire }, of: &postings, in: entry, by: priced, gains: gains)
        var moves = Moves(types: types, before: before, gains: gains, fees: fees)
        var out = move(tracked, of: postings, in: entry, failing: lines.failing, &moves)
        sharePrices(&out, of: postings, by: priced, moves)
        // An entry that failed realises no gain. A line joins only once
        // every failure of the entry is known, gains included.
        if failures.count != before { orderFailures(from: before, moves) }
        let generated = failures.count == before ? realise(moves.disposals, gains: gains, in: entry, into: &out) : []
        rejoinFees(&moves, into: &out, of: written, from: before)
        let moved = lines.joined.filter { index, _ in !failures[before...].contains { $0.postingIndex == index } }
        let joined = join(moved, into: &out, types: types, of: postings, in: entry)
        return derived(written, fees.rejoined(out), generated: generated, joined: joined)
    }

    /// Whether `entry` balances. Only one eliding its gain can be read that
    /// does not (`Transaction.requireBalanced`), and that is reported.
    private mutating func isBalanced(_ entry: Transaction) -> Bool {
        guard let gain = entry.postings.firstIndex(where: \.isElidedGain), case .unbalanced =
            TransactionBalancing.verdicts(of: entry.postings, written: entry.writtenDigits, lots: context).real
        else { return true }
        fail(.wrongGain, "This multi-commodity transaction is unbalanced.", in: entry, at: gain)
        return false
    }

    /// Each of `postings` with the lots it moves: the fees that are disposed
    /// of first, and then the postings at `tracked`, in the order the entry
    /// writes them, but for the transfers of one commodity, which move at
    /// once (`transfer(_:of:in:_:into:)`). Those at `failing` move nothing,
    /// and are reported for the reason given.
    private mutating func move(
        _ tracked: [Int], of postings: [Posting], in entry: Transaction, failing: [Int: String], _ moves: inout Moves,
    ) -> [[Posting]] {
        var out = postings.map { [$0] }
        let isPaidFirst = { [moves] (index: Int) in index >= moves.fees.count && moves.types[index] == .dispose }
        let rest = tracked.filter { !isPaidFirst($0) }.sorted(by: moves.fees.precedes)
        for index in tracked.filter(isPaidFirst) + rest {
            if let message = failing[index] {
                fail(.noLotAmount, message, in: entry, at: index)
                continue
            }
            switch moves.types[index] {
            case .transferFrom, .transferTo:
                transfer(index, of: postings, in: entry, &moves, into: &out)
                giveBackFailed(postings[index].amount.commodity, of: entry, &moves)
            case .dispose: out[index] = dispose(index, of: postings, in: entry, into: &moves)
            case .acquire: out[index] = [acquire(index, of: postings, in: entry)]
            default:
                fail(.unclassified, "\(postings[index].amount.commodity) is declared lotful (commodity lots: tag) but "
                    + "this posting was not classified as acquire, dispose, or transfer.", in: entry, at: index)
            }
        }
        return out
    }

    /// Puts the failures of an entry, from `before` on, in the order
    /// hledger 2.0 meets them: a lot's two costs are compared before any
    /// posting is classified, a fee split off a transfer is disposed of
    /// next, then the transfers are checked to add up, and only then does
    /// it take any other lot, posting by posting.
    private mutating func orderFailures(from before: Int, _ moves: Moves) {
        let staged = failures.indices[before...].map { offset in
            let index = failures[offset].postingIndex ?? 0
            let isFee = index >= moves.fees.count && moves.types[index] == .dispose
            let stage = switch failures[offset].kind {
            case .basisDiffersFromCost: 0
            case _ where isFee: 1
            case .mismatchedTransfer: 2
            default: 3
            }
            return (stage, offset)
        }
        failures[before...] = ArraySlice(staged.sorted { $0 < $1 }.map { failures[$0.1] })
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
    ///
    /// A line that pays another commodity out as it takes those units, `$-6`
    /// and `1 ABC`, is one posting moving out of lots, and hledger 2.0 has
    /// it neither take the lot nor move any: its amounts are `aside`.
    private mutating func withElidedBases(_ entry: Transaction) -> (postings: [Posting], aside: Set<Int>) {
        var (postings, aside) = (entry.postings, Set<Int>())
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
            // Nor is an elided source any of theirs where a bare posting moves
            // units of the commodity too: `10 ABC {$3}` beside `-10 ABC` and
            // `10 ABC` is a lot of its own, and the line sends bare units.
            guard posting.amount.quantity > 0 || !entry.postings.contains(where: { other in
                other.kind == posting.kind && !other.isElided && other.costBasis == nil
                    && other.amount.commodity == posting.amount.commodity
            }) else { continue }
            let line = postings.indices.filter { postings[$0].isElided && postings[$0].kind == posting.kind }
            guard posting.amount.quantity < 0 || line.allSatisfy({ postings[$0].amount.quantity >= 0 }) else {
                aside.formUnion(line)
                continue
            }
            posting.costBasis = lots.first?.costBasis
            if isTracked(posting) { postings[index] = posting }
        }
        return (postings, aside)
    }

    /// The postings of an entry that move lots: its tracked lot postings,
    /// and a bare asset posting receiving a commodity no line declares
    /// lotful from another account's posting that names its lot, which
    /// hledger 2.0 reads as the transfer's destination.
    mutating func trackedPostings(_ postings: [Posting]) -> [Int] {
        let tracked = postings.indices.filter { isTracked(postings[$0]) }
        var senders: [String: Set<String>] = [:]
        for index in tracked where postings[index].costBasis != nil && postings[index].amount.quantity < 0 {
            let (account, commodity) = (postings[index].accountName, postings[index].amount.commodity)
            guard !context.lotCommodities.contains(commodity), !context.isLiability(account) else { continue }
            senders[commodity, default: []].insert(account)
        }
        guard !senders.isEmpty else { return tracked }
        let isMoving = Set(tracked)
        return postings.indices.filter { index in
            let posting = postings[index]
            return isMoving.contains(index) || posting.kind == .real && posting.amount.quantity > 0
                && posting.costBasis == nil && posting.price == nil
                && senders[posting.amount.commodity]?.contains { $0 != posting.accountName } == true
                && mayHoldLots(posting)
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
