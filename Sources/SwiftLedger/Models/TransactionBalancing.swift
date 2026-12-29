import Foundation

/// Whether one balancing group of a transaction balances, and how.
///
/// A transaction has two groups, its real postings and its bracketed ones, and
/// each gets a verdict of its own. Parenthesised postings are in neither.
public enum BalanceVerdict: Sendable, Equatable {
    /// Every commodity nets to zero, to within half of the last decimal place
    /// the entry writes it in.
    case balanced
    /// The group is left in exactly two commodities of opposite sign and
    /// nothing priced: money changed from one into the other. `from` is in the
    /// commodity of the first posting in either of the two, priced or not,
    /// which is the one hledger hangs its inferred cost on. Neither amount is
    /// a cost and nothing is written to the file for it.
    case exchange(from: Amount, to: Amount) // swiftlint:disable:this identifier_name
    /// What each commodity is off by, in order of first appearance, with a
    /// priced posting counted at what it cost.
    case unbalanced([Amount])
}

/// The fraction digits one posting's numbers have in the file it was read
/// from. `nil` for a number nobody wrote: an inferred amount, or anything
/// built in code.
struct WrittenDigits {
    var amount: Int?
    var price: Int?
    /// A balance assertion's, which counts toward the places its entry
    /// rounds a calculated amount to when the posting is an assignment
    /// (`JournalParser.roundingCalculated(_:)`), and toward nothing else.
    var assertion: Int?
    /// The places the cost of a balance assignment, `= 4 ABC @ $70.00`, is
    /// written with, which the leg that takes that cost writes its price
    /// with (`JournalParser.assign`).
    var assertionCost: Int?
    /// Whether the amount is an amount expression's result, which until
    /// its entry rounds it holds every digit it came to, `amount` being the
    /// places its expression counts toward the entry's.
    var isCalculated = false
}

/// The one place that decides whether postings balance. `Transaction.init`,
/// `JournalParser` and `LedgerManager` all ask here, so an editor that asks
/// the same question cannot be told something a save disagrees with.
///
/// Both rules were measured against hledger 1.52.4.
enum TransactionBalancing {
    /// The verdict for each group of `postings`.
    ///
    /// - Parameters:
    ///   - postings: Every posting of the entry, parenthesised ones included:
    ///     the digits they are written with count.
    ///   - written: The digits the file wrote, index for index with
    ///     `postings`, when the entry came out of the parser.
    ///   - formats: The styles a serializer would write a number with, as
    ///     `formats(_:writing:)` settles them. `nil` measures each number at
    ///     the digits it needs, the loosest a code-built entry can be held
    ///     to.
    ///   - lots: What the journal declares about lots and accounts, which
    ///     decides what an entry holding a lot balances at (`LotContext`).
    static func verdicts(
        of postings: [Posting],
        written: [WrittenDigits]? = nil,
        formats: [String: CommodityFormat]? = nil,
        lots: LotContext = LotContext(),
    ) -> (real: BalanceVerdict, bracketed: BalanceVerdict) {
        var lots = lots
        let postings = written == nil ? asRebuilt(postings, lots: lots) : postings
        let formats = written == nil ? formats.map { Self.formats($0, writing: postings, lots: lots) } : formats
        return groupVerdicts(of: postings, written: written, formats: formats, lots: &lots)
    }

    /// The verdict for each group of `postings`, priced at what they balance
    /// at (`LotContext.balancing`), with the real group's gain postings left
    /// out (`gains(in:written:formats:lots:)`).
    private static func groupVerdicts(
        of postings: [Posting], written: [WrittenDigits]?, formats: [String: CommodityFormat]?,
        lots: inout LotContext,
    ) -> (real: BalanceVerdict, bracketed: BalanceVerdict) {
        let amountPlaces = amountPlaces(of: postings, written: written, formats: formats)
        var priced = lots.balancing(postings, places: amountPlaces)
        // A fee split off its source writes no digits of its own.
        let places = places(
            of: Array(priced[..<postings.count]), amountPlaces: amountPlaces, written: written, formats: formats,
        )
        let gains = gains(in: postings, written: written, formats: formats, lots: &lots)
        let real = { (priced: [Posting]) in
            let counted = priced.indices.filter { priced[$0].kind == .real && !gains.contains($0) }
            return verdict(of: counted.map { priced[$0] }, places: places)
        }
        // A virtual fee's split has no real posting to pay: it goes unsplit.
        if case .unbalanced = real(priced), priced.count > postings.count {
            priced = lots.balancing(postings, places: amountPlaces, keepingFees: true)
        }
        return (
            real(priced),
            verdict(of: priced.filter { $0.kind == .balancedVirtual }, places: places),
        )
    }

    /// `postings`, an entry built in code, with the lines it took from an
    /// entry that elided their amounts (`Posting.isElided`) counted as
    /// elided only while a rebuilt entry writes them without an amount
    /// again (`JournalSerializer.infersElided(_:lots:)`). An edit that
    /// changes what the line would be filled with has it written out, and
    /// the next parse reads it as written: the elided `assets:a  -10 ABC`
    /// of a gift, reused in a sale for `$550`, is a written disposal then,
    /// and the gain beside it is left out of the balance
    /// (`LotContext.gains(in:balances:)`). The parser's own entries are
    /// elided exactly as the file wrote them and are not asked.
    static func asRebuilt(_ postings: [Posting], lots: LotContext) -> [Posting] {
        guard postings.contains(where: \.isElided), !JournalSerializer.infersElided(postings, lots: lots)
        else { return postings }
        return postings.map { posting in
            var posting = posting
            posting.isElided = false
            return posting
        }
    }

    /// The indices of the postings of `postings`, one entry's, that its
    /// balance leaves out as gains (`LotContext.gains(in:balances:)`), its
    /// conversion costs recorded to the places `written` or `formats` gives.
    static func gains(
        in postings: [Posting], written: [WrittenDigits]?, formats: [String: CommodityFormat]? = nil,
        lots: inout LotContext,
    ) -> [Int] {
        guard !lots.holdsNoLot(postings) else { return [] }
        let amountPlaces = amountPlaces(of: postings, written: written, formats: formats)
        let priced = lots.balancing(postings, places: amountPlaces, keepingFees: true)
        let real = priced.indices.filter { priced[$0].kind == .real }
        // hledger 2.0 guesses at a gain by what is left at cost alone, to the
        // last digit: two commodities may be an exchange, whatever has a
        // price beside them.
        let gains = lots.gains(in: real.map { priced[$0] }) { group in
            let left = residuals(of: group, places: [:])
            return left.isEmpty || left.count == 2 && (left[0].quantity < 0) != (left[1].quantity < 0)
        }
        return gains.sorted().map { real[$0] }
    }

    /// The styles `JournalSerializer` writes an entry's numbers with:
    /// `formats`, unless the entry balances only at fewer digits than they
    /// write, and then the same styles at the digits each number needs.
    ///
    /// hledger 2.0 balances an entry at the digits it writes, so `-1 USD`
    /// pays for `1 EUR @ 1.5 USD` in a file that writes dollars to the cent.
    /// Written at two places, the entry would be off by fifty cents and the
    /// file would not load back, so it is written as `hledger print` writes
    /// it, at the digits it needs.
    static func formats(
        _ formats: [String: CommodityFormat], writing postings: [Posting], lots: LotContext = LotContext(),
    ) -> [String: CommodityFormat] {
        var lots = lots
        let written = postings
        func balances(_ formats: [String: CommodityFormat]) -> Bool {
            // A conversion posting matches a cost to the places it is
            // written to, so the styles decide which costs it records.
            let verdicts = groupVerdicts(of: written, written: nil, formats: formats, lots: &lots)
            return [verdicts.real, verdicts.bracketed].allSatisfy {
                if case .unbalanced = $0 { false } else { true }
            }
        }
        guard !balances(formats) else { return formats }
        var needed = formats
        for amount in written.flatMap({ [$0.amount, $0.price?.amount] }).compactMap(\.self) {
            var format = formats[amount.commodity] ?? .default(for: amount.commodity)
            format.fractionDigits = 0
            needed[amount.commodity] = format
        }
        return balances(needed) ? needed : formats
    }

    /// The last decimal place each commodity is written in: the most digits
    /// among the posting amounts in it, or, for a commodity no posting amount
    /// is in, among the prices in it. `amountPlaces` is `amountPlaces(of:written:formats:)`
    /// of the postings before `LotContext.balancing` priced them, which
    /// changes only prices and so leaves it the same.
    private static func places(
        of postings: [Posting],
        amountPlaces places: [Int],
        written: [WrittenDigits]?,
        formats: [String: CommodityFormat]?,
    ) -> [String: Int] {
        var amounts: [String: Int] = [:]
        var prices: [String: Int] = [:]
        for (index, posting) in postings.enumerated() {
            let commodity = posting.amount.commodity
            amounts[commodity] = max(amounts[commodity] ?? 0, places[index])
            if let price = posting.price?.amount {
                prices[price.commodity] = max(
                    prices[price.commodity] ?? 0, written?[index].price ?? digits(of: price, formats: formats),
                )
            }
        }
        return prices.merging(amounts) { _, fromAmounts in fromAmounts }
    }

    /// The places each of `postings` writes its amount to: the digits the
    /// file wrote, or those `formats` would write.
    private static func amountPlaces(
        of postings: [Posting], written: [WrittenDigits]?, formats: [String: CommodityFormat]?,
    ) -> [Int] {
        postings.indices.map { index in
            if let places = written?[index].amount { return places }
            let posting = postings[index]
            // An amount a unit alias divided counts at the places its style
            // shows, as the parser counts it. A sixth of an hour has no last
            // digit of its own, so with no style for its commodity it counts
            // at the places one unit of the digit the line wrote needs: `10
            // min` at two places of an hour, which a minute off still shows.
            let divided = posting.unitAliasDigits.map { formats?[posting.amount.commodity]?.fractionDigits ?? $0 }
            return divided ?? digits(of: posting.amount, formats: formats)
        }
    }

    private static func digits(of amount: Amount, formats: [String: CommodityFormat]?) -> Int {
        let format = formats.map { $0[amount.commodity] ?? .default(for: amount.commodity) }
        return (format ?? CommodityFormat()).writtenFractionDigits(of: amount.quantity)
    }

    private static func verdict(of group: [Posting], places: [String: Int]) -> BalanceVerdict {
        // Step 1: what each posting contributes, a priced one at its cost.
        let residuals = residuals(of: group, places: places)
        guard !residuals.isEmpty else { return .balanced }

        // Step 2: the amounts as written, keyed by commodity and price. A
        // priced sum goes only when it is exactly zero; an unpriced one goes
        // when rounding calls it zero.
        let left = sums(group.map { (Key($0), $0.amount) })
            .filter { entry in
                guard entry.key.price != nil else { return !isZero(entry.amount, places: places) }
                return entry.amount.quantity != Decimal.zero
            }
        guard left.count == 2,
              left.allSatisfy({ $0.key.price == nil }),
              (left[0].amount.quantity < 0) != (left[1].amount.quantity < 0)
        else { return .unbalanced(residuals) }

        // The priced postings have to cancel in what they cost as well as in
        // what they moved. A per-unit price that nets to no quantity costs
        // nothing; a total price is charged in full on every posting that
        // carries it, so `4 AAPL @@ 1500 USD`, `6 AAPL @@ 1500 USD` and
        // `-10 AAPL @@ 1500 USD` move nothing and still cost 1500.
        let costs = sums(
            group.filter { $0.price != nil }.map { ($0.atCost.commodity, $0.atCost) },
        )
        guard costs.allSatisfy({ isZero($0.amount, places: places) }) else { return .unbalanced(residuals) }

        // `left` is in the order of the first unpriced posting, but hledger
        // takes the commodity of the first posting in either of the two,
        // priced or not, so a priced pair that cancels can put it first.
        let first = group.first { posting in left.contains { $0.amount.commodity == posting.amount.commodity } }
        let fromIndex = first?.amount.commodity == left[1].amount.commodity ? 1 : 0
        return .exchange(from: left[fromIndex].amount, to: left[1 - fromIndex].amount)
    }

    private static func residuals(of group: [Posting], places: [String: Int]) -> [Amount] {
        sums(group.map { ($0.atCost.commodity, $0.atCost) }).map(\.amount).filter { !isZero($0, places: places) }
    }

    private struct Key: Hashable {
        var commodity: String
        var price: PostingPrice?

        /// Keys `posting` on its price's kind, quantity and commodity. The
        /// side the price's symbol is written on is spelling and is left
        /// out, so `10 AAPL @ $150` and `-10 AAPL @ 150 $` sum to zero, as
        /// they do in hledger 1.52.4.
        init(_ posting: Posting) {
            commodity = posting.amount.commodity
            price = posting.price.map { price in
                let amount = Amount(quantity: price.amount.quantity, commodity: price.amount.commodity)
                return switch price {
                case .perUnit: .perUnit(amount)
                case .total: .total(amount)
                }
            }
        }
    }

    /// Sums amounts per key, in order of first appearance. Each sum keeps the
    /// commodity spelling of the first amount under its key.
    private static func sums<K: Hashable>(_ entries: [(K, Amount)]) -> [(key: K, amount: Amount)] {
        var order: [K] = []
        var totals: [K: Amount] = [:]
        for (key, amount) in entries {
            guard let total = totals[key] else {
                order.append(key)
                totals[key] = amount
                continue
            }
            totals[key] = Amount(
                quantity: total.quantity + amount.quantity,
                commodity: total.commodity,
                commodityIsPrefix: total.commodityIsPrefix,
            )
        }
        return order.compactMap { key in totals[key].map { (key, $0) } }
    }

    /// At most half a unit of the last place the entry writes the commodity
    /// in, the boundary included. A commodity with no place on record has to
    /// be exactly zero.
    private static func isZero(_ amount: Amount, places: [String: Int]) -> Bool {
        // `Decimal.nan` compares below everything, so it would pass the test
        // underneath. It is never zero.
        guard !amount.quantity.isNaN else { return false }
        guard let place = places[amount.commodity] else { return amount.quantity == .zero }
        return abs(amount.quantity) * 2 <= Decimal(sign: .plus, exponent: -place, significand: 1)
    }
}

extension Transaction {
    /// The styles `JournalSerializer` writes this entry's numbers with
    /// (`TransactionBalancing.formats(_:writing:)`). An entry that still
    /// carries its source lines is replayed from them and needs none worked
    /// out.
    func writingFormats(_ formats: [String: CommodityFormat]) -> [String: CommodityFormat] {
        sourceText == nil ? TransactionBalancing.formats(formats, writing: postings) : formats
    }
}

public extension Transaction {
    /// Whether `postings` balance, per group, without throwing: what an editor
    /// asks on every keystroke.
    ///
    /// - Parameters:
    ///   - postings: Every posting of the draft, parenthesised ones included.
    ///   - formats: The styles the journal writes numbers with. Pass the
    ///     journal's `commodityFormats` to get the answer a save gives. `nil`
    ///     measures each number at the digits it needs.
    ///   - journal: The journal the entry goes into, whose declarations
    ///     decide what an entry holding a lot balances at, as
    ///     `init(date:description:postings:balancedIn:)` says.
    static func balance(
        of postings: [Posting],
        formats: [String: CommodityFormat]? = nil,
        in journal: Journal? = nil,
    ) -> (real: BalanceVerdict, bracketed: BalanceVerdict) {
        TransactionBalancing.verdicts(
            of: postings, formats: formats, lots: journal.map(LotContext.init(journal:)) ?? LotContext(),
        )
    }
}

extension Transaction {
    /// Throws for the first group that does not balance, real postings first,
    /// so that the message an ordinary mistake produces is the ordinary one.
    /// The commodity named is the first one the group is off in, in the order
    /// the entry writes them. An exchange is not an error.
    ///
    /// An entry with two or more postings to Conversion accounts, of any
    /// kind, records its conversion with them, so hledger 2.0 refuses a cost
    /// on one of them, which would say the conversion twice. A lone priced
    /// conversion posting is an ordinary exchange.
    /// An elided gain takes what is left in `hledger -I`: `checkLots()` reports it.
    static func requireBalanced(
        _ postings: [Posting],
        written: [WrittenDigits]? = nil,
        formats: [String: CommodityFormat]? = nil,
        lots: LotContext = LotContext(),
    ) throws {
        // Only a priced posting can be the cost refused, so an entry with
        // none, most of them, has no account typed for it.
        if postings.indices.contains(where: { postings[$0].price != nil }) {
            var types = lots
            let conversions = postings.filter { types.type(of: $0) == .conversion }
            if conversions.count > 1, let priced = conversions.first(where: { $0.price != nil }) {
                let reason = "conversion postings must not have a cost"
                throw LedgerError.unreadableAmount("\(priced.amount)", reason: reason)
            }
        }
        let verdicts = TransactionBalancing.verdicts(of: postings, written: written, formats: formats, lots: lots)
        let elidesGain = postings.contains(where: \.isElidedGain)
        if case let .unbalanced(residuals) = verdicts.real, let first = residuals.first, !elidesGain {
            throw LedgerError.unbalancedTransaction(commodity: first.commodity, imbalance: first.quantity)
        }
        if case let .unbalanced(residuals) = verdicts.bracketed, let first = residuals.first {
            throw LedgerError.unbalancedBracketedPostings(
                commodity: first.commodity, imbalance: first.quantity,
            )
        }
    }
}

extension Posting {
    /// The places one unit of the last digit the line wrote takes in the
    /// commodity a unit alias divided it into, or `nil` when no alias
    /// divided it (`writtenAmounts`): 2 for `10 min` in hours, 3 for `1.5
    /// min`. A divided amount holds as many digits as a `Decimal` does.
    var unitAliasDigits: Int? {
        guard let written = writtenAmounts?.amount, written.quantity != amount.quantity, amount.quantity != 0
        else { return nil }
        let ratio = abs(NSDecimalNumber(decimal: written.quantity / amount.quantity).doubleValue)
        let unit = Int(ceil(log10(ratio) - 1e-9))
        return CommodityFormat().writtenFractionDigits(of: written.quantity) + max(0, unit)
    }
}
