import Foundation

/// What a journal's file tree declares that decides how an entry holding a
/// lot balances, as hledger 2.0 balances it with lots on, and the rules it
/// balances by.
///
/// A lot posting is a real posting that writes a lot, `{…}` after its
/// amount or a lot subaccount, or one in a commodity a `commodity` line
/// tags `lots:`, in an account no `lots: NONE` tag takes out of tracking.
/// One that adds to a lot with no `@` cost balances at the cost the lot
/// names; and in an entry where one takes from a lot, the postings to Gain
/// accounts are left out of the balance, since the gain is what the
/// disposal realises over the lot's cost. A Gain account is one typed `G`
/// by a declaration or by its name (`AccountDeclarations`); failing any,
/// hledger takes every posting to an account that is no asset, liability
/// or equity together, if the entry balances without them and not with
/// them, so a gain split over two income accounts is read as one.
///
/// Every one of these is declared anywhere in the file tree, below an entry
/// as well as above it, so the parser reads them before the entries
/// (`JournalParser.withDeclarations(_:_:)`). Without a journal, as for a
/// transaction built in code, accounts are typed by their names alone and
/// no commodity is tracked.
struct LotContext {
    private(set) var lotCommodities: Set<String> = []
    var accounts = AccountDeclarations()
    /// Whether the file tree declares anything beyond what names say, so
    /// that a journal declaring nothing is read once.
    private(set) var declaresAnything = false

    init() {}

    init(journal: Journal) {
        accounts = AccountDeclarations(journal: journal)
        lotCommodities = Set(accounts.commodityLots.filter { $0.value.value.uppercased() != "NONE" }.keys)
        declaresAnything = !lotCommodities.isEmpty || accounts.declaresAnything
    }

    /// Whether some entry of `journal` may hold a lot posting, for a parse
    /// to read it again by these declarations only when they can matter.
    func mayHoldLots(_ journal: Journal) -> Bool {
        !lotCommodities.isEmpty || journal.transactions.contains { $0.postings.contains { $0.costBasis != nil } }
    }

    /// Whether none of `postings`, one entry's, is a lot posting or could be
    /// read as one: no commodity is tagged `lots:` and none of them writes a
    /// lot. `isLotPosting(_:)` and `isLotful(_:)` are then false for every one
    /// of them, so no posting takes units of a lot, no account is a gain, and
    /// `balancing` changes nothing beyond `withoutRedundantCosts`. Most
    /// entries are so, and a caller asking first skips that bookkeeping. The
    /// postings are read in place, since copying each one out is the cost
    /// being saved.
    func holdsNoLot(_ postings: [Posting]) -> Bool {
        lotCommodities.isEmpty && !postings.indices.contains { postings[$0].costBasis != nil }
    }

    /// Whether `posting` is a lot posting. One in a commodity tagged
    /// `lots:` that writes no lot is one only in an account some
    /// declaration or name types, as hledger 2.0 tracks it: elsewhere it
    /// neither acquires nor disposes of anything.
    mutating func isLotPosting(_ posting: Posting) -> Bool {
        guard posting.kind == .real else { return false }
        if posting.costBasis != nil { return true }
        guard lotCommodities.contains(posting.amount.commodity), accounts.type(of: posting.accountName) != nil
        else { return false }
        return accounts.lotsTag(of: posting.accountName)?.tag.value.uppercased() != "NONE"
    }

    /// `postings`, one entry's, each with the cost it balances at as its
    /// price: the one it writes, or, when it adds to a lot and writes none,
    /// the lot's cost per unit. A liability holds short lots, which a
    /// negative amount adds to.
    ///
    /// Where a lot commodity's units net to zero within a balancing group,
    /// the entry moves lots rather than buys them, and hledger 2.0 prices
    /// none of it from a lot: a destination that names its own lot,
    /// `10 ABC {$60}` against `-10 ABC`, is checked against the source and
    /// not paid for. A fee taken in the commodity on the way, `0.01 ETH @
    /// $3500` to an expense beside `-10 ETH` and `9.99 ETH`, is split off
    /// the source at the fee's own price, which pays for it, so the fee's
    /// price is left out here.
    ///
    /// Nor is a lot priced at its basis in an entry with another posting,
    /// one writing no lot, to an equity account, of any kind: the usual opening entry, `10 AAPL
    /// {$50}` beside an elided `equity:opening-balances`, brings the units
    /// in from equity, which takes `-10 AAPL`, as hledger 2.0 reads it. An
    /// amount written in another commodity is then an exchange, priced as
    /// any other is. `elided` names the accounts of the entry's postings
    /// that write no amount yet, which count here too. `places` gives the
    /// places each posting writes its amount to, where they are known.
    mutating func balancing(_ postings: [Posting], elided: [String] = [], places: [Int]? = nil) -> [Posting] {
        let postings = withoutRedundantCosts(postings, places: places)
        // Most entries hold no lot, and nothing below changes one of them.
        // The postings are read in place rather than copied out one by one.
        guard postings.indices.contains(where: { index in
            postings[index].costBasis != nil
                || !lotCommodities.isEmpty && lotCommodities.contains(postings[index].amount.commodity)
        }) else { return postings }
        // A priced posting taking from a lot is a disposal, and no side of
        // a transfer: `10 ABC {$50}` beside `-10 ABC @ $60` buys a lot and
        // sells one, as hledger 2.0 reads it, and the lot is priced.
        let disposals = Set(postings.indices.filter { postings[$0].price != nil && reduces(postings[$0]) })
        let netZero = Set(postings.indices.filter { index in
            let (kind, commodity) = (postings[index].kind, postings[index].amount.commodity)
            return postings.indices.filter { other in
                !disposals.contains(other) && postings[other].kind == kind
                    && postings[other].amount.commodity == commodity
            }.reduce(Decimal.zero) { $0 + postings[$1].amount.quantity } == .zero
        })
        let others = postings.filter { $0.costBasis == nil }.map(\.accountName) + elided
        let fromEquity = others.contains { accounts.type(of: $0)?.base == .equity }
        return postings.indices.map { index in
            var posting = postings[index]
            guard posting.kind != .virtual else { return posting }
            // A lot costed in its own commodity, `15 X {1 X}`, nets its
            // units against what pays for them. hledger 2.0 prices it all
            // the same when a line elides the payment, which it infers at
            // the lot's cost.
            let ownCost = posting.costBasis?.cost?.commodity == posting.amount.commodity
                && (!elided.isEmpty || postings.contains(where: \.isElided))
            if posting.price == nil, posting.costBasis != nil, !netZero.contains(index) || ownCost, !fromEquity {
                posting.price = posting.basisPrice(isLiability: isLiability(posting.accountName))
            } else if posting.price != nil, netZero.contains(index), isFee(posting, among: postings) {
                posting.price = nil
            }
            return posting
        }
    }

    /// Whether `posting` is a fee taken in a lot commodity out of a
    /// transfer: a positive lot posting to an account that is no asset or
    /// liability, beside one unpriced asset posting taking from a lot in
    /// the same commodity.
    private mutating func isFee(_ posting: Posting, among postings: [Posting]) -> Bool {
        guard posting.amount.quantity > 0, isLotPosting(posting),
              ![.asset, .liability].contains(type(of: posting)?.base) else { return false }
        // From several sources, hledger 2.0 counts the fee's price.
        return postings.count { source in
            source.kind == posting.kind && source.price == nil && source.amount.commodity == posting.amount.commodity
                && type(of: source)?.base == .asset && isLotPosting(source) && reduces(source)
        } == 1
    }

    /// The indices of the postings in `group`, one balancing group's, that
    /// are left out of its balance: none unless a posting takes units of a
    /// lot (`takesLotUnits(_:)`), and then every posting to a Gain account,
    /// one in a lot commodity too, as hledger 2.0 leaves them out: `5 AAPL`
    /// beside `revenues:gain  -5 AAPL` balances at nothing. `balances` says
    /// whether some of the group balances, for hledger's guess at a gain
    /// when no Gain account is written to. A disposal with no price is
    /// priced by the rest, so the group balances either way, and hledger
    /// guesses then too: `-2 ABC` beside `$110` and `income:trading $-10`
    /// sells for $110, the $10 being the gain. Not where a line is elided:
    /// hledger fills that line first, and the group then balances.
    ///
    /// A line that elided its amount takes no units here, whatever it was
    /// filled with. hledger 2.0 picks an entry's gain postings before it
    /// fills an elided line, by the amounts the file wrote
    /// (`transactionTagGainPostings`), so a disposal only the filled line
    /// makes sets no gain aside: `expenses:gifts  10 ABC` and
    /// `revenues:gain  $-5` beside an elided `assets:a` balance with the
    /// gain counted, the line taking `-10 ABC` and `$5`. Nor does it make a
    /// written posting beside it a transfer: an elided
    /// `equity:conversion` filled with `-10 ABC` leaves `liabilities:a  10
    /// ABC` a disposal, and the gain beside it is left out.
    mutating func gains(in group: [Posting], balances: ([Posting]) -> Bool) -> Set<Int> {
        // A group holding no lot has no posting that takes units of one
        // (`holdsNoLot(_:)`), so it is answered before any is copied.
        guard !holdsNoLot(group) else { return [] }
        let written = group.filter { !$0.isElided }
        let disposals = written.filter { takesLotUnits($0, in: written) }
        guard !disposals.isEmpty else { return [] }
        let gains = Set(group.indices.filter { type(of: group[$0]) == .gain })
        let priceless = disposals.contains { $0.price == nil } && !group.contains(where: \.isElided)
        guard gains.isEmpty, priceless || !balances(group) else { return gains }
        let candidates = group.indices.filter { index in
            let posting = group[index]
            let base = type(of: posting)?.base
            return !isLotful(posting) && !posting.isElidedGain && ![.asset, .liability, .equity].contains(base)
        }
        guard !candidates.isEmpty else { return [] }
        let without = group.indices.filter { !candidates.contains($0) }.map { group[$0] }
        return balances(without) ? Set(candidates) : []
    }

    /// Whether each of `accounts`, in an entry where `written` are the
    /// postings that write an amount, is one a gain posting is to, which
    /// takes no part in the balance: a Gain account where a lot posting
    /// takes from a lot. An elided one is left as `Posting.isElidedGain`.
    mutating func gains(_ accounts: [String], among written: [Posting]) -> [Bool] {
        // The entry is asked first, and once: most hold no lot, and typing
        // an account by its name matches it against every declaration's
        // pattern.
        guard written.contains(where: { takesLotUnits($0, in: written) }) else {
            return [Bool](repeating: false, count: accounts.count)
        }
        return accounts.map { self.accounts.type(of: $0) == .gain }
    }

    /// Whether `posting` of `group` takes units of a lot in a way that makes
    /// the postings to Gain accounts beside it gains, as hledger 2.0 reads
    /// it: as `isDisposal(_:in:)` says, in whatever account, an untyped one
    /// included, which tracks no lot.
    private mutating func takesLotUnits(_ posting: Posting, in group: [Posting]) -> Bool {
        isLotful(posting) && isDisposal(posting, in: group, anyAccount: true)
    }

    /// Whether `posting` is a lot posting (`isLotPosting(_:)`), or would be
    /// in a typed account: a real one in a commodity tagged `lots:` that
    /// no `lots: NONE` declaration covers.
    private mutating func isLotful(_ posting: Posting) -> Bool {
        isLotPosting(posting) || posting.kind == .real && lotCommodities.contains(posting.amount.commodity)
            && accounts.lotsTag(of: posting.accountName)?.tag.value.uppercased() != "NONE"
    }

    /// Whether `posting` of `postings`, one rebuilt entry's, is written with
    /// no amount: the one zero, in an entry that disposes of a lot, on a
    /// posting that is no lot posting and to no asset, liability or equity
    /// account. hledger 2.0 reads a written amount there as the gain the
    /// disposal realises, and a `$0` the parser filled in for a line that
    /// wrote nothing, or the zero an elided gain posting holds, would be
    /// read as a gain of nothing and refused. Written with no amount, it
    /// reads back as it was read. Not where another line is elided
    /// (`Posting.isElided`): hledger fills that one, and the zero beside it
    /// is no gain.
    mutating func writesElided(_ posting: Posting, among postings: [Posting]) -> Bool {
        let real = postings.filter { $0.kind == .real }
        guard posting.kind == .real, !real.contains(where: \.isElided) else { return false }
        return isZeroGain(posting) && real.contains { isDisposal($0, in: real) }
            && real.count { isZeroGain($0) } == 1
    }

    private mutating func isZeroGain(_ posting: Posting) -> Bool {
        posting.amount.isZero && posting.price == nil && posting.balanceAssertion == nil && !posting.isElidedGain
            && !isLotPosting(posting)
            && ![.asset, .liability, .equity].contains(type(of: posting)?.base)
    }

    /// Whether `posting` takes from a lot in a way that realises a gain:
    /// not when it writes no price and Conversion postings take its units,
    /// which makes it a transfer, as hledger 2.0 reads it.
    private mutating func isDisposal(_ posting: Posting, in group: [Posting], anyAccount: Bool = false) -> Bool {
        guard anyAccount || isLotPosting(posting), reduces(posting) else { return false }
        return posting.price != nil || !group.contains { other in
            other.amount.commodity == posting.amount.commodity
                && (other.amount.quantity < 0) != (posting.amount.quantity < 0)
                && type(of: other) == .conversion
        }
    }

    /// Whether `posting` takes from a lot rather than adding to one: a
    /// negative amount in an asset, a positive one in a liability, which
    /// holds short lots.
    mutating func reduces(_ posting: Posting) -> Bool {
        isLiability(posting.accountName) ? posting.amount.quantity > 0 : posting.amount.quantity < 0
    }

    mutating func isLiability(_ account: String) -> Bool {
        accounts.type(of: account)?.base == .liability
    }

    mutating func type(of posting: Posting) -> DetailedAccountType? {
        accounts.type(of: posting.accountName)
    }
}

public extension Posting {
    /// As `balancingAmount`, with the account typed by what `journal`
    /// declares as well as by its name: a negative amount adds to a short
    /// lot in an account a `type: L` line declares a liability, and weighs
    /// in at the lot's cost.
    func balancingAmount(in journal: Journal) -> Amount {
        var lots = LotContext(journal: journal)
        return lots.balancing([self])[0].atCost
    }
}

extension Posting {
    /// What the posting weighs in its balance, once `LotContext.balancing`
    /// has set the price it balances at.
    var atCost: Amount {
        price?.cost(of: amount.quantity) ?? amount
    }

    /// The price a posting adding to its lot with none of its own balances
    /// at: the lot's cost per unit, or the total a `{{…}}` lot was written
    /// with (`CostBasis.total(of:)`). A posting taking from the lot has none.
    func basisPrice(isLiability: Bool) -> PostingPrice? {
        guard let cost = costBasis?.cost, isLiability ? amount.quantity < 0 : amount.quantity > 0 else { return nil }
        return costBasis?.total(of: amount.quantity).map(PostingPrice.total) ?? .perUnit(cost)
    }
}
