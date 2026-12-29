import Foundation

extension LotEngine {
    /// How hledger 2.0 reads each of the lot postings at `tracked`: as an
    /// acquisition, a disposal, or one side of a transfer, or not at all,
    /// which it reports. Their prices, written or inferred, are on
    /// `postings` already.
    ///
    /// A liability holds short lots: a negative posting there sells short,
    /// which acquires a lot, and a positive one covers, which disposes of
    /// one. A liability is never one side of a transfer.
    ///
    /// In an asset, a posting leaving a lot is a transfer when another
    /// account of the entry receives the same units: the same quantity of
    /// the commodity, or, written without a price, any of it, unless an
    /// account that is no asset receives just what the posting sends. One
    /// that names its lot is a transfer too when the units the entry moves
    /// without a price add up on both sides, or when equity moves some too
    /// and it has no price, as a closing entry moves lots out. Anything
    /// else leaving a lot is a disposal.
    ///
    /// A posting entering one is the other side of such a transfer by the
    /// same rules, or, with no price, whenever another account of the entry
    /// gives any of the commodity; failing that it acquires a lot, when it
    /// has a price, a lot cost, or another commodity in the entry to be paid
    /// with. A bare posting with none of these is not classified. Within one
    /// account, unpriced postings of one quantity pair up first
    /// (`sameAccountTransfers(_:in:)`).
    ///
    /// A posting writing its lot cost and no price, in an entry with a
    /// posting to equity naming no lot, in any commodity, and whose units
    /// the entry takes from somewhere, brings the lot in from equity: it
    /// is the other side of a transfer with no source, in a liability too,
    /// and opens the lot from the cost it writes, as the usual opening
    /// entry does (`LotContext.balancing(_:elided:)`).
    ///
    /// Each posting is read on its own here, at the price it writes, was
    /// given by the entry's payment, or, in `priced`, at its lot's cost. A
    /// line read as several, of one amount each, is read again as the one
    /// posting hledger 2.0 keeps of it (`readLines`), and the amounts of such
    /// lines receive no units another posting sends (`hiddenLegs(_:in:)`),
    /// nor do those `aside` (`withElidedBases(_:)`).
    ///
    /// The `fees` split off a source are read as any posting is, but no sum
    /// of a transfer's units counts them. A fee is so disposed of, unless
    /// another account names a lot for exactly as many units, or an asset
    /// receives them: then it is one side of a transfer too. That is the
    /// case of every fee that writes its own lot, `0.1 ETSY {$80}` to an
    /// expense, which hledger 2.0 hands the units to. For an expense or a
    /// revenue tracks lots only as a side of a transfer, and those that are
    /// one here are added to `tracked`.
    mutating func classify(
        _ tracked: inout [Int], in postings: [Posting], by priced: [Posting], fees: Fees, aside: Set<Int>,
    ) -> [Int: LotPostingType] {
        let hidden = hiddenLegs(tracked, in: Array(postings[..<fees.count])).union(aside)
        var postings = postings
        for index in postings.indices where postings[index].price == nil {
            postings[index].price = priced[index].price
        }
        let flows = postings.indices.filter { index in
            postings[index].kind == .real && postings[index].costBasis != nil && postings[index].amount.quantity != 0
                && [.expense, .revenue].contains(context.type(of: postings[index])?.base)
        }
        var types: [Int: LotPostingType] = [:]
        var assets: [Int] = []
        for index in tracked + flows {
            if context.isLiability(postings[index].accountName) {
                types[index] = context.reduces(postings[index]) ? .dispose
                    : isFromEquity(index, in: postings) ? .transferTo
                    : isPaid(index, in: postings) ? .acquire : nil
            } else {
                assets.append(index)
            }
        }
        classifyAssets(assets, in: postings, hiding: hidden, fees: fees, into: &types)
        for index in flows where ![.transferFrom, .transferTo].contains(types[index]) {
            types[index] = nil
        }
        tracked = (tracked + flows.filter { types[$0] != nil }).sorted()
        return types
    }

    private mutating func classifyAssets(
        _ assets: [Int], in postings: [Posting], hiding hidden: Set<Int>, fees: Fees,
        into types: inout [Int: LotPostingType],
    ) {
        for (source, destination) in sameAccountTransfers(assets.sorted(by: fees.precedes), in: postings) {
            (types[source], types[destination]) = (.transferFrom, .transferTo)
        }
        let tracked = Set(assets)
        let inflows = assets.filter { postings[$0].amount.quantity > 0 }
        let left = assets.filter { types[$0] == nil }
        let outflows = left.filter { postings[$0].amount.quantity < 0 }
        // An asset receiving a commodity no line declares lotful holds no
        // lots of it when it writes none, and is a counterpart all the same.
        let untracked = outflows.isEmpty ? [] : postings.indices.filter { index in
            let posting = postings[index]
            return !tracked.contains(index) && !hidden.contains(index) && posting.kind == .real
                && posting.amount.quantity > 0 && mayHoldLots(posting)
        }
        let receiving = left.filter { postings[$0].amount.quantity > 0 && !hidden.contains($0) } + untracked
        let (into, from) = (Counterparts(receiving, of: postings), Counterparts(outflows, of: postings))
        // What such an asset receives is among the units that add up, but
        // not what it sends.
        let summed = Counterparts(evenlyMoved: (left + untracked).filter { $0 < fees.count }, of: postings)
        let receivers = inflows.filter { context.type(of: postings[$0])?.base == .asset }
        for index in outflows {
            let posting = postings[index]
            let isNamed = posting.costBasis != nil
            let isMoved = into.match(posting)
                || isNamed && index < fees.count && posting.price == nil && summed.receive(posting)
                || isNamed && equityCounterpart(of: index, in: postings)
                || !isNamed && posting.price == nil && !isPaidAway(index, in: postings) && receivers.contains { other in
                    postings[other].accountName != posting.accountName
                        && postings[other].amount.commodity == posting.amount.commodity
                }
            types[index] = isMoved ? .transferFrom : .dispose
        }
        for index in inflows where types[index] == nil {
            let posting = postings[index]
            guard posting.costBasis != nil else {
                types[index] = posting.price == nil && from.send(posting) ? .transferTo
                    : isPaid(index, in: postings) ? .acquire : nil
                continue
            }
            let isMoved = from.match(posting) || posting.price == nil && summed.send(posting)
                || isFromEquity(index, in: postings)
            types[index] = isMoved ? .transferTo : .acquire
        }
    }

    /// Whether the account of `posting` is an asset no `lots: NONE` tag takes
    /// out of tracking, which may hold lots, whatever the commodity.
    mutating func mayHoldLots(_ posting: Posting) -> Bool {
        context.type(of: posting)?.base == .asset
            && !context.isOptedOut(posting.accountName)
    }

    /// The pairs of `assets` that move as many units out of an account as
    /// into it again, neither with a price: a transfer from the account to
    /// itself, as hledger 2.0 reads it, whose postings are no other
    /// posting's counterpart. Where more leave than enter, or the other way,
    /// the last ones written are the transfer. An elided line that took its
    /// lot from the posting it balances is in no pair.
    private mutating func sameAccountTransfers(
        _ assets: [Int], in postings: [Posting],
    ) -> [(source: Int, destination: Int)] {
        struct Units: Hashable {
            var account: String
            var commodity: String
            var quantity: Decimal
        }
        let units = { (index: Int) in
            let (account, amount) = (postings[index].accountName, postings[index].amount)
            return Units(account: account, commodity: amount.commodity, quantity: abs(amount.quantity))
        }
        var receiving: [Units: [Int]] = [:]
        let moving = assets.filter { index in
            let posting = postings[index]
            return posting.price == nil && context.isLotPosting(posting)
                && !(posting.isElided && posting.costBasis != nil)
        }
        for index in moving where postings[index].amount.quantity > 0 {
            receiving[units(index), default: []].append(index)
        }
        return moving.filter { postings[$0].amount.quantity < 0 }.reversed().compactMap { source in
            receiving[units(source)]?.popLast().map { (source, $0) }
        }
    }

    /// Whether an account that is no asset receives exactly the units the
    /// posting at `index` sends: they are paid away there, and the units
    /// another asset receives are none of them.
    private mutating func isPaidAway(_ index: Int, in postings: [Posting]) -> Bool {
        postings.contains { other in
            other.amount.commodity == postings[index].amount.commodity
                && other.amount.quantity == -postings[index].amount.quantity
                && context.type(of: other)?.base != .asset
        }
    }

    /// Whether the posting at `index` has something to cost a new lot by:
    /// a lot cost, a price, or another commodity in the entry to pay with.
    private func isPaid(_ index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        return posting.costBasis != nil || posting.price != nil
            || postings.contains { $0.kind == .real && $0.amount.commodity != posting.amount.commodity }
    }

    /// Whether the posting at `index` writes its lot cost and no price, in
    /// an entry with a posting to equity naming no lot, where the entry's
    /// unpriced postings in its commodity net to nothing: the units come from
    /// somewhere, equity or an elided line. Where they do not, an equity
    /// posting in another commodity pays for the lot, `-$100` for `10 XYZ
    /// {$10}`, which hledger 2.0 reads as bought, and so is a lot that
    /// writes no cost, `2 AAPL {}`.
    private mutating func isFromEquity(_ index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        guard posting.costBasis?.cost != nil, posting.price == nil, postings.contains(where: { other in
            other.costBasis == nil && other.amount.quantity != 0 && context.type(of: other)?.base == .equity
        }) else { return false }
        return postings.filter { other in
            other.kind == .real && other.price == nil && other.amount.commodity == posting.amount.commodity
        }.reduce(Decimal.zero) { $0 + $1.amount.quantity } == 0
    }

    /// Whether `postings` hold, beside the unpriced lot posting at `index`,
    /// an equity posting naming no lot that moves the same commodity,
    /// either way: `-3 ABC {$3}` and `4 ABC` beside `-1 ABC` from equity are
    /// a transfer, of unequal sides, and beside the same from an expense the
    /// first is a disposal.
    private mutating func equityCounterpart(of index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        guard posting.price == nil else { return false }
        return postings.contains { other in
            other.kind == .real && other.costBasis == nil && other.amount.commodity == posting.amount.commodity
                && other.amount.quantity != 0 && context.type(of: other)?.base == .equity
        }
    }
}

/// The accounts of some postings of an entry, looked up by the units they
/// move, so that an entry of hundreds of postings is gone through once and
/// not once for each.
private struct Counterparts {
    private struct Units: Hashable {
        var commodity: String
        var quantity: Decimal
    }

    private var matching: [Units: Set<String>] = [:]
    private var receivers: [String: Set<String>] = [:]
    private var senders: [String: Set<String>] = [:]

    init(_ indices: [Int], of postings: [Posting]) {
        for index in indices {
            let (account, amount) = (postings[index].accountName, postings[index].amount)
            matching[Units(commodity: amount.commodity, quantity: abs(amount.quantity)), default: []].insert(account)
            if amount.quantity < 0 {
                senders[amount.commodity, default: []].insert(account)
            } else {
                receivers[amount.commodity, default: []].insert(account)
            }
        }
    }

    /// Of the postings at `indices`, those that write no price, in the
    /// commodities whose units they move add up to as many leaving as
    /// entering. One with a price is a trade beside them.
    init(evenlyMoved indices: [Int], of postings: [Posting]) {
        let unpriced = indices.filter { postings[$0].price == nil }
        var sums: [String: Decimal] = [:]
        for index in unpriced {
            sums[postings[index].amount.commodity, default: 0] += postings[index].amount.quantity
        }
        self.init(unpriced.filter { sums[postings[$0].amount.commodity] == 0 }, of: postings)
    }

    /// Whether another account than that of `posting` moves the same
    /// quantity of the same commodity.
    func match(_ posting: Posting) -> Bool {
        let units = Units(commodity: posting.amount.commodity, quantity: abs(posting.amount.quantity))
        return matching[units]?.contains { $0 != posting.accountName } ?? false
    }

    /// Whether another account receives units of the commodity of `posting`.
    func receive(_ posting: Posting) -> Bool {
        receivers[posting.amount.commodity]?.contains { $0 != posting.accountName } ?? false
    }

    /// Whether another account sends units of the commodity of `posting`.
    func send(_ posting: Posting) -> Bool {
        senders[posting.amount.commodity]?.contains { $0 != posting.accountName } ?? false
    }
}
