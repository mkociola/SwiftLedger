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
    /// the commodity, or, written without a price, any of it. One that
    /// names its lot is a transfer too when the units the entry moves
    /// without a price add up on both sides, or when equity takes the other
    /// side and it has no price, as a closing entry moves lots out. Anything
    /// else leaving a lot is a disposal.
    ///
    /// A posting entering one is the other side of such a transfer by the
    /// same rules, or, with no price, whenever the entry transfers the
    /// commodity at all; failing that it acquires a lot, when it has a
    /// price, a lot cost, or another commodity in the entry to be paid
    /// with. A bare posting with none of these is not classified.
    ///
    /// A posting writing its lot cost and no price, in an entry with a
    /// posting to equity naming no lot, in any commodity, and whose units
    /// the entry takes from somewhere, brings the lot in from equity: it
    /// is the other side of a transfer with no source, in a liability too,
    /// and opens the lot from the cost it writes, as the usual opening
    /// entry does (`LotContext.balancing(_:elided:)`).
    ///
    /// Each posting is read on its own here. A line read as several, of
    /// one amount each, is read again as the one posting hledger 2.0 keeps
    /// of it (`readLines`), and the amounts of such lines at `hidden`
    /// receive no units another posting sends (`hiddenLegs(_:in:)`).
    mutating func classify(
        _ tracked: [Int], in postings: [Posting], hiding hidden: Set<Int> = [],
    ) -> [Int: LotPostingType] {
        var types: [Int: LotPostingType] = [:]
        var assets: [Int] = []
        for index in tracked {
            if context.isLiability(postings[index].accountName) {
                types[index] = context.reduces(postings[index]) ? .dispose
                    : isFromEquity(index, in: postings) ? .transferTo
                    : isPaid(index, in: postings) ? .acquire : nil
            } else {
                assets.append(index)
            }
        }
        let outflows = assets.filter { postings[$0].amount.quantity < 0 }
        let inflows = assets.filter { postings[$0].amount.quantity > 0 }
        for index in outflows {
            let receiving = inflows.filter { !hidden.contains($0) }
            types[index] = isTransferFrom(index, to: inflows, receiving: receiving, of: assets, in: postings)
                ? .transferFrom : .dispose
        }
        let sources = outflows.filter { types[$0] == .transferFrom }
        for index in inflows {
            types[index] = entering(index, from: outflows, sources: sources, of: assets, in: postings)
        }
        return types
    }

    private mutating func isTransferFrom(
        _ index: Int, to inflows: [Int], receiving: [Int], of assets: [Int], in postings: [Posting],
    ) -> Bool {
        let posting = postings[index]
        if counterpart(of: index, among: receiving, in: postings) { return true }
        if posting.costBasis != nil, sumCounterpart(of: index, among: assets, in: postings) { return true }
        if posting.costBasis != nil, equityCounterpart(of: index, in: postings) { return true }
        return posting.price == nil && inflows.contains { other in
            postings[other].accountName != posting.accountName
                && postings[other].amount.commodity == posting.amount.commodity
        }
    }

    private mutating func entering(
        _ index: Int, from outflows: [Int], sources: [Int], of assets: [Int], in postings: [Posting],
    ) -> LotPostingType? {
        let posting = postings[index]
        let commodity = posting.amount.commodity
        let fromLots = sources.filter { postings[$0].amount.commodity == commodity }
        if posting.costBasis != nil {
            let transfers = counterpart(of: index, among: outflows, in: postings)
                || sumCounterpart(of: index, among: assets, in: postings) || isFromEquity(index, in: postings)
            return transfers ? .transferTo : .acquire
        }
        if posting.price == nil, !fromLots.isEmpty { return .transferTo }
        if fromLots.contains(where: { postings[$0].costBasis != nil }) { return .transferTo }
        return !fromLots.isEmpty || isPaid(index, in: postings) ? .acquire : nil
    }

    /// Whether the posting at `index` has something to cost a new lot by:
    /// a lot cost, a price, or another commodity in the entry to pay with.
    private func isPaid(_ index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        return posting.costBasis != nil || posting.price != nil
            || postings.contains { $0.kind == .real && $0.amount.commodity != posting.amount.commodity }
    }

    /// Whether another account of the entry moves the same quantity of the
    /// same commodity the other way, among `others`.
    private func counterpart(of index: Int, among others: [Int], in postings: [Posting]) -> Bool {
        let posting = postings[index]
        return others.contains { other in
            postings[other].accountName != posting.accountName
                && postings[other].amount.commodity == posting.amount.commodity
                && abs(postings[other].amount.quantity) == abs(posting.amount.quantity)
        }
    }

    /// Whether the units of the commodity the entry moves without a price,
    /// among `assets`, add up to as many leaving as entering, with another
    /// account on the other side.
    private func sumCounterpart(of index: Int, among assets: [Int], in postings: [Posting]) -> Bool {
        let posting = postings[index]
        let unpriced = assets.filter {
            postings[$0].price == nil && postings[$0].amount.commodity == posting.amount.commodity
        }
        let leaving = unpriced.filter { postings[$0].amount.quantity < 0 }
        let entering = unpriced.filter { postings[$0].amount.quantity > 0 }
        let total = { (indices: [Int]) in indices.reduce(Decimal.zero) { $0 + abs(postings[$1].amount.quantity) } }
        guard total(leaving) == total(entering) else { return false }
        let otherSide = posting.amount.quantity < 0 ? entering : leaving
        return otherSide.contains { postings[$0].accountName != posting.accountName }
    }

    /// Whether the posting at `index` writes its lot cost and no price, in
    /// an entry with a posting to equity naming no lot, where the entry's
    /// postings in its commodity net to nothing: the units come from
    /// somewhere, equity or an elided line. Where they do not, an equity
    /// posting in another commodity pays for the lot, `-$100` for `10 XYZ
    /// {$10}`, which hledger 2.0 reads as bought, and so is a lot that
    /// writes no cost, `2 AAPL {}`.
    private mutating func isFromEquity(_ index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        let units = postings.filter { $0.kind == .real && $0.amount.commodity == posting.amount.commodity }
            .reduce(Decimal.zero) { $0 + $1.amount.quantity }
        return posting.costBasis?.cost != nil && posting.price == nil && units == .zero && postings.contains { other in
            other.costBasis == nil && other.amount.quantity != 0 && context.type(of: other)?.base == .equity
        }
    }

    /// Whether `postings` hold, beside the unpriced lot posting at `index`,
    /// an equity posting naming no lot that moves the same commodity the
    /// other way.
    private mutating func equityCounterpart(of index: Int, in postings: [Posting]) -> Bool {
        let posting = postings[index]
        guard posting.price == nil else { return false }
        return postings.contains { other in
            other.kind == .real && other.costBasis == nil && other.amount.commodity == posting.amount.commodity
                && other.amount.quantity != 0 && (other.amount.quantity < 0) != (posting.amount.quantity < 0)
                && context.type(of: other)?.base == .equity
        }
    }
}
