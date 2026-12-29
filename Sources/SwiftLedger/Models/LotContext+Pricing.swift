import Foundation

extension LotContext {
    /// `postings`, one entry's, each with the cost it balances at as its
    /// price: the one it writes, or, when it adds to a lot and writes none,
    /// the lot's cost per unit. A liability holds short lots, which a
    /// negative amount adds to.
    ///
    /// A fee taken in a lot commodity out of a transfer, `0.01 ETH @ $3500`
    /// to an expense beside `-10 ETH` and `9.99 ETH`, is split off the
    /// source at the fee's own price (`feeSplits(in:countingElided:)`),
    /// which pays for it: `-0.01 ETH @ $3500` comes after the postings, and
    /// the source is left with `-9.99 ETH`. hledger 2.0 does so only in a
    /// journal that tags some commodity `lots:`, and refuses an entry whose
    /// fee writes a total, `@@ $35`, and which no elided real line balances:
    /// the split does not pay for it there. Beside one it does here, as at
    /// the same price per unit, where hledger charges the line for it a
    /// second time. With `keepingFees` nothing is split off, which is how
    /// hledger 2.0 guesses which postings are gains.
    ///
    /// `elided` names the accounts of the entry's postings that write no
    /// amount yet, and `fillsReal` says whether one of them is real, which
    /// alone can pay for a fee. `places` gives the places each posting
    /// writes its amount to, where they are known.
    mutating func balancing(
        _ postings: [Posting], elided: [String] = [], fillsReal: Bool = false, places: [Int]? = nil,
        keepingFees: Bool = false,
    ) -> [Posting] {
        let postings = withoutRedundantCosts(postings, places: places)
        // Most entries hold no lot, and nothing below changes one of them.
        guard !holdsNoLot(postings) else { return postings }
        var priced = pricingBases(postings, elided: elided)
        for index in priced.indices where priced[index].kind == .virtual {
            priced[index].price = postings[index].price
        }
        guard !lotCommodities.isEmpty, !keepingFees else { return priced }
        let isFilled = fillsReal || postings.contains { $0.isElided && $0.kind == .real }
        // What an elided line is filled with is not known yet.
        for (source, takers) in feeSplits(in: priced, countingElided: false).sorted(by: { $0.key < $1.key }) {
            for taker in takers where priced[taker].price != nil {
                if case .total = priced[taker].price, !isFilled { continue }
                priced.append(priced[source].paying(priced[taker]))
                priced[source].amount += priced[taker].amount
            }
        }
        return priced
    }

    /// `postings`, one entry's, each that adds to a lot with no price of its
    /// own priced at the lot's cost, as hledger 2.0 prices it before it
    /// balances the entry.
    ///
    /// Not where the entry moves the units rather than buys them: another
    /// account sends exactly as many, at whatever price, or the unpriced
    /// units of the commodity add up to nothing. A destination that names
    /// its own lot, `10 ABC {$60}` against `-10 ABC`, is checked against the
    /// source and not paid for, and what an entry pays beside `1 ABC {$3}`
    /// and `-1 ABC` is for its other units. An elided line sends nothing
    /// here, since hledger 2.0 fills it later, by these prices.
    ///
    /// Nor in an entry with another posting, one writing no lot, to an
    /// equity account, of any kind: the usual opening entry, `10 AAPL {$50}`
    /// beside an elided `equity:opening-balances`, brings the units in from
    /// equity, which takes `-10 AAPL`, as hledger 2.0 reads it. An amount
    /// written in another commodity is then an exchange, priced as any other
    /// is. `elided` names accounts that count here too.
    mutating func pricingBases(_ postings: [Posting], elided: [String] = []) -> [Posting] {
        guard postings.contains(where: { $0.costBasis != nil }) else { return postings }
        let others = Set(postings.lazy.filter { $0.costBasis == nil }.map(\.accountName) + elided)
        guard !others.contains(where: { accounts.type(of: $0)?.base == .equity }) else { return postings }
        let sent = SentUnits(postings)
        return postings.map { posting in
            guard posting.price == nil,
                  let price = posting.basisPrice(isLiability: isLiability(posting.accountName)),
                  !sent.supply(posting) else { return posting }
            var posting = posting
            posting.price = price
            return posting
        }
    }

    /// The fees taken out of the transfers of `postings`, one entry's: the
    /// postings paid, by the index of the source that pays them.
    ///
    /// An unpriced asset source that sends more units than the assets of
    /// the entry receive without a price pays the rest as a fee: to the
    /// first posting outside the assets and liabilities that takes exactly
    /// the rest, or else to all such postings, when they take it together.
    /// Where neither adds up, nothing is a fee, and the transfer is one of
    /// unequal sides. A source whose units no asset receives gives them
    /// away, and pays no fee. A virtual posting counts on either side, and a
    /// line that wrote no amount only where `countingElided`.
    mutating func feeSplits(in postings: [Posting], countingElided: Bool) -> [Int: [Int]] {
        var received: [String: Decimal] = [:]
        var takers: [String: [Int]] = [:]
        var sources: [Int] = []
        for (index, posting) in postings.enumerated() where countingElided || !posting.isElided {
            let commodity = posting.amount.commodity
            let base = type(of: posting)?.base
            switch (base, posting.amount.quantity) {
            case let (.asset, units) where units < 0:
                if posting.price == nil, isLotPosting(posting) { sources.append(index) }
            case let (.asset, units):
                let keepsLots = posting.costBasis != nil || !isOptedOut(posting.accountName)
                if posting.price == nil, keepsLots { received[commodity, default: 0] += units }
            case let (_, units) where units > 0 && base != .liability:
                takers[commodity, default: []].append(index)
            default: break
            }
        }
        var splits: [Int: [Int]] = [:]
        for source in sources {
            let sent = postings[source].amount
            guard let kept = received[sent.commodity], kept > 0, let takers = takers[sent.commodity] else { continue }
            splits[source] = paid(-sent.quantity - kept, by: takers, in: postings)
        }
        return splits
    }

    /// Those of `takers` that take `rest` units as a fee: the first that
    /// takes exactly as many, or all of them together.
    private func paid(_ rest: Decimal, by takers: [Int], in postings: [Posting]) -> [Int]? {
        if let taker = takers.first(where: { postings[$0].amount.quantity == rest }) { return [taker] }
        return takers.reduce(0) { $0 + postings[$1].amount.quantity } == rest ? takers : nil
    }

    /// Whether a `lots: NONE` tag takes `account` out of lot tracking.
    func isOptedOut(_ account: String) -> Bool {
        accounts.lotsTag(of: account)?.tag.value.uppercased() == "NONE"
    }
}

extension Posting {
    /// The part of this source of a transfer that pays `fee`, at the fee's
    /// price. It moves as many units, so a total stays the total: $10 for
    /// three units, a third at a time, would pay $9.99…9 of it.
    func paying(_ fee: Posting) -> Posting {
        var part = self
        part.amount = fee.amount.negated
        part.price = fee.price
        part.balanceAssertion = nil
        return part
    }
}

/// The units the postings of one entry send, looked up by how many they are,
/// so that an entry of hundreds of lots is gone through once and not once
/// for each.
private struct SentUnits {
    /// The accounts moving one amount of a commodity, and whether any of
    /// them does so without a price.
    private struct Movers {
        var accounts: Set<String> = []
        var isUnpriced = false
    }

    private struct Units: Hashable {
        var commodity: String
        var quantity: Decimal
    }

    private var movers: [Units: Movers] = [:]
    /// What the unpriced postings of each commodity add up to, and the
    /// accounts sending some of it.
    private var unpriced: [String: (total: Decimal, senders: Set<String>)] = [:]

    init(_ postings: [Posting]) {
        for posting in postings where !posting.isElided {
            let (commodity, quantity) = (posting.amount.commodity, posting.amount.quantity)
            let units = Units(commodity: commodity, quantity: quantity)
            movers[units, default: Movers()].accounts.insert(posting.accountName)
            guard posting.price == nil else { continue }
            movers[units]?.isUnpriced = true
            unpriced[commodity, default: (0, [])].total += quantity
            if quantity < 0 { unpriced[commodity]?.senders.insert(posting.accountName) }
        }
    }

    /// Whether the entry sends the units `posting` receives, rather than
    /// pays for them: as many leave another account, or leave its own with
    /// no price, or the unpriced units add up to nothing and some leave
    /// another account.
    func supply(_ posting: Posting) -> Bool {
        let commodity = posting.amount.commodity
        let isOther = { (account: String) in account != posting.accountName }
        if let same = movers[Units(commodity: commodity, quantity: -posting.amount.quantity)],
           same.isUnpriced || same.accounts.contains(where: isOther) { return true }
        guard let unpriced = unpriced[commodity], unpriced.total == 0 else { return false }
        return unpriced.senders.contains(where: isOther)
    }
}
