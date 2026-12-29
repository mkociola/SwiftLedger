import Foundation

/// A lot error hledger 2.0 reports, which its `-I` flag skips.
///
/// hledger refuses such a file. The parser loads it, as `hledger -I` does and
/// as it loads a failing balance assertion, so that an editor can still open
/// the file and fix the line; `Ledger.checkLots()` is how the app finds out.
public struct LotFailure: Sendable, Hashable {
    /// What is wrong, one case per kind of error hledger 2.0 reports.
    public enum Kind: Sendable, Hashable {
        /// A posting's account ends in a part in braces that is no lot name,
        /// `Assets:{foo}`, or names no date and cost, `Assets:{2026-01-15}`.
        case invalidLotName
        /// A lot subaccount and the lot written after the amount give one
        /// part differently.
        case conflictingLotName
        /// A `lots:` tag names no method hledger knows.
        case unknownMethod
        /// An account's `lots:` tag names no method at all.
        case methodWithoutValue
        /// A commodity line says `lots: NONE`, which only an account may.
        case noneOnCommodity
        /// An acquisition writes a lot cost and an `@` cost that disagree at
        /// the places the lot cost is written with.
        case basisDiffersFromCost
        /// An acquisition of a commodity tracked by lots has no cost to give
        /// its lot.
        case noAcquisitionCost
        /// A posting of a commodity tracked by lots is no acquisition,
        /// disposal or transfer.
        case unclassified
        /// A disposal or an acquisition holds several amounts and no one
        /// amount to move: hledger 2.0 reads the line a balance assignment
        /// or an elided amount fills in several commodities as one posting.
        case noLotAmount
        /// A disposal takes from an account that holds no lot of the
        /// commodity.
        case noLotsAvailable
        /// A disposal's lot selector matches none of the account's lots.
        case noLotsMatching
        /// A disposal takes more units than the lots it may take from hold.
        case insufficientLots
        /// A selector matches more than one lot where the method is SPECID.
        case ambiguousSelector
        /// A disposal names no lot where the method is SPECID.
        case selectorRequired
        /// A disposal has no price and no posting takes its units in kind.
        case noSellingPrice
        /// The gain postings an entry writes do not add up to the gain its
        /// disposals realise, or one written with no amount stands in an
        /// entry that does not balance without it, which no gain makes good.
        case wrongGain
        /// A lot is made with the date and label of one made before, of the
        /// same commodity in any account.
        case duplicateLot
        /// A transfer's destinations receive more units than its sources
        /// send, or none of them, where no equity posting takes them.
        case mismatchedTransfer
        /// A transfer's destination writes a lot other than the one its
        /// units come from.
        case transferChangesLot
        /// One side of a transfer writes a price, and a transfer sells
        /// nothing.
        case pricedTransfer
        /// A disposal by FIFOALL, LIFOALL or HIFOALL takes lots of its own
        /// account where another account holds lots the method takes first.
        case globalMethodOrder
        /// One account takes a commodity by a global method, FIFOALL,
        /// LIFOALL, HIFOALL or AVERAGEALL, and another account holding it by
        /// another method.
        case mixedGlobalMethod
        /// An AVERAGE or AVERAGEALL pool would take a lot costed in another
        /// commodity than the lots it holds, which it cannot average.
        case mixedPoolCommodities
    }

    /// The entry the failure is in, as the journal holds it, or `nil` for a
    /// declaration.
    public let transaction: Transaction?
    /// Which of `transaction.postings` it is in, where it is one posting's.
    public let postingIndex: Int?
    /// Which error it is, so that an app can tell one from another without
    /// reading `message`, whose words are hledger's and may change with it.
    public let kind: Kind
    /// What hledger 2.0 says, in its words, the place in the file left out.
    public let message: String
}

/// The units of one lot an account holds, as `hledger balance --lots` shows
/// them under the account's lot subaccount.
public struct LotBalance: Sendable, Hashable {
    /// The account holding the lot, the lot subaccount's parent.
    public let account: String
    /// The lot: the date it was acquired on, its label, and what one unit of
    /// it cost.
    public let basis: CostBasis
    /// The units held.
    public let amount: Amount
}

public extension Ledger {
    /// Every lot error in the journal, declarations first and then in the
    /// order hledger 2.0 tracks lots in: entries by date, and entries of one
    /// date in the order they are read, an included file's at its `include`
    /// line.
    ///
    /// hledger stops at the first. This goes on, so one failure can hide
    /// another only where it has to: an entry that fails leaves the lots as
    /// they were for the posting that failed, and keeps whatever else it
    /// does. A disposal that cannot take its lots takes none, and its
    /// entry's gain goes unchecked, since there is no gain to check it
    /// against; a transfer whose source fails delivers nothing, so that its
    /// destination is not reported over the same units again. An
    /// acquisition whose two costs disagree adds its lot at the cost the lot
    /// names, which is the one a later selector names it by. An unknown
    /// method is read as FIFO, the default.
    func checkLots() -> [LotFailure] {
        lotProcessing.failures
    }

    /// The lots every account holds, as `hledger balance --lots` shows them,
    /// on `asOf` or else after every entry: by account, and each account's
    /// in the order the journal writes them, none that is empty.
    ///
    /// An account's `balance(for:)` holds its lots' units too, as hledger's
    /// balance report does; what it holds outside them is the difference.
    ///
    /// A lot's units are summed by commodity alone: `ABC -2` takes from the
    /// lot `2 ABC` bought, and the lot shows the style its first posting
    /// wrote.
    func lots(asOf: JournalDate? = nil) -> [LotBalance] {
        struct Key: Hashable {
            let account: String
            let basis: CostBasis
            let commodity: String
        }
        var order: [LotBalance] = []
        var held: [Key: Decimal] = [:]
        for transaction in entries {
            for posting in transaction.postings where asOf.map({ (posting.date ?? transaction.date) <= $0 }) ?? true {
                guard let basis = Self.lot(of: posting) else { continue }
                let lot = LotBalance(
                    account: posting.accountName, basis: basis.identity,
                    amount: Amount(
                        quantity: 0, commodity: posting.amount.commodity,
                        commodityIsPrefix: posting.amount.commodityIsPrefix,
                    ),
                )
                let key = Key(account: lot.account, basis: lot.basis, commodity: lot.amount.commodity)
                if held[key] == nil { order.append(lot) }
                held[key, default: .zero] += posting.amount.quantity
            }
        }
        return order.enumerated().sorted { lhs, rhs in
            let (left, right) = (lhs.element.account, rhs.element.account)
            return left == right ? lhs.offset < rhs.offset : left < right
        }
        .compactMap { _, lot in
            let key = Key(account: lot.account, basis: lot.basis, commodity: lot.amount.commodity)
            guard let quantity = held[key], quantity != .zero else { return nil }
            let amount = Amount(
                quantity: quantity, commodity: lot.amount.commodity, commodityIsPrefix: lot.amount.commodityIsPrefix,
            )
            return LotBalance(account: lot.account, basis: lot.basis, amount: amount)
        }
    }
}

extension Ledger {
    /// The lot `posting` holds units of: the one the lot engine read it as
    /// acquiring or taking from, or else the one its lot subaccount names,
    /// which holds what is posted to it whether or not a lot was read from
    /// the posting, as hledger's balance report shows it.
    static func lot(of posting: Posting) -> CostBasis? {
        if let reading = posting.lotReading, let type = reading.type {
            guard type != .gain, let basis = posting.costBasis else { return nil }
            return reading.isPooled ? CostBasis(date: basis.date, label: basis.label) : basis
        }
        return posting.writtenAccountName.flatMap(Transaction.lotSubaccount(of:))?.basis
    }

    /// The account hledger 2.0 books `posting` to with lots tracked: the
    /// lot subaccount of the lot it acquires, takes from or receives,
    /// `assets:stocks:{2026-01-10, "0001", $50}`, its cost shown in the
    /// commodity's style, with the further places its cost needs, up to
    /// eight, and left out of a lot of an AVERAGE pool. Any other posting
    /// keeps its account.
    static func lotAccount(of posting: Posting, formats: [String: CommodityFormat]) -> String {
        guard let type = posting.lotType, type != .gain, let lot = lot(of: posting) else { return posting.accountName }
        let cost = lot.cost.map { cost in
            var format = formats[cost.commodity] ?? .default(for: cost.commodity)
            format.fractionDigits = max(format.fractionDigits, min(LotEngine.places(of: cost.quantity), 8))
            let rounded = Amount(
                quantity: LotEngine.rounded(cost.quantity, format.fractionDigits), commodity: cost.commodity,
                commodityIsPrefix: cost.commodityIsPrefix,
            )
            return QueryPosting.displayed(Posting(accountName: "", amount: rounded), formats: [cost.commodity: format])
        }
        let parts = [lot.date?.description, lot.label.map { "\"\($0)\"" }, cost].compactMap(\.self)
        return "\(posting.accountName):{\(parts.joined(separator: ", "))}"
    }

    /// The journal's entries as hledger 2.0 reads them with lots tracked,
    /// in file order (`LotEngine`): what every balance, statement, report
    /// and assert rule of `Ledger` is made of. Balance assertions are the
    /// exception, checked against the journal's own entries as hledger 2.0
    /// checks them, before it tracks lots.
    var entries: [Transaction] {
        lotProcessing.transactions
    }

    var lotProcessing: LotProcessing {
        lotCache.value { LotEngine.process(journal) }
    }
}

extension CostBasis {
    /// The lot this names, without the spelling or the places it was written
    /// with, so that two spellings of one lot are one key. The cost keeps the
    /// side its symbol stands on, which every posting of one lot shares, so
    /// that a `LotBalance` shows `$50` as its postings do.
    var identity: CostBasis {
        CostBasis(date: date, label: label, cost: cost.map {
            Amount(quantity: $0.quantity, commodity: $0.commodity, commodityIsPrefix: $0.commodityIsPrefix)
        })
    }
}

/// What `LotEngine` makes of a journal.
struct LotProcessing {
    var transactions: [Transaction]
    var failures: [LotFailure]
}

/// Holds what `Ledger` derives from its journal by tracking lots, worked out
/// the first time it is asked for and kept, so that a ledger nobody asks
/// about lots pays nothing and one that is asked pays once. A new journal
/// gets a new cache (`Ledger.journal`).
final class LotCache: @unchecked Sendable {
    private let lock = NSLock()
    private var processing: LotProcessing?

    func value(_ make: () -> LotProcessing) -> LotProcessing {
        lock.lock()
        defer { lock.unlock() }
        if let processing { return processing }
        let made = make()
        processing = made
        return made
    }
}
