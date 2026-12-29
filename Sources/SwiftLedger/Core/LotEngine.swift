import Foundation

/// hledger 2.0's lot tracking, run over a whole journal to derive the
/// entries `Ledger` reports on and the lot errors `Ledger.checkLots()`
/// reports (issue #151).
///
/// Lots are tracked entry by entry in the order hledger tracks them, by date
/// and then in the order the entries are read, an included file's at its
/// `include` line, which is the order `Journal.transactions` lists them in.
/// Each entry holding a lot posting comes out as hledger's `print -x` shows
/// it: an acquisition with its lot dated, labelled and costed, a disposal or
/// a transfer with the lot it took from, split per lot where it took from
/// several, a fee taken out of a transfer split off as a disposal of its
/// own, its price where the other postings imply one, and the gain it
/// realises, filled in or generated. The entry keeps the postings its file
/// writes (`Transaction.writtenPostings`), so nothing inferred is ever
/// written.
struct LotEngine {
    /// Where lots are held: one account's units of one commodity.
    struct Holding: Hashable {
        var account: String
        var commodity: String
    }

    /// One lot an account holds: the lot, dated and costed, its units, and
    /// what those units cost in all.
    ///
    /// The total is kept apart from the cost per unit, as hledger 2.0 keeps
    /// it: `3 ABC {{$100}}` costs $100/3 apiece, which repeats past the
    /// digits a `Decimal` holds, and the last units sold still cost exactly
    /// what is left of the $100.
    struct HeldLot {
        var basis: CostBasis
        var quantity: Decimal
        var cost: Amount?
        /// The places hledger 2.0 shows the units with: the most any
        /// posting that moved them wrote, `3.0` for 5 less 1.9 and 0.1.
        var places = 0
    }

    /// The units an AVERAGE or AVERAGEALL pool holds and what they cost in
    /// all, which every lot in it shares per unit. The unit cost is worked
    /// out only as units come in, and stays while they leave, as hledger 2.0
    /// keeps it: worked out again from what an uneven share left, it would
    /// drift in its last digits from one disposal to the next.
    struct Pool {
        var quantity: Decimal
        var cost: Amount
        let unitCost: Amount

        init(quantity: Decimal, cost: Amount, unitCost: Amount? = nil) {
            (self.quantity, self.cost) = (quantity, cost)
            self.unitCost = unitCost ?? cost / quantity
        }

        /// This pool with the units of `other` added. Their unit costs are
        /// averaged, rather than what they cost in all, which a transfer of
        /// part of a lot rounds (`LotEngine.share(of:at:_:of:)`).
        func adding(_ other: Pool) -> Pool {
            let whole = quantity + other.quantity
            var average = (unitCost * quantity + other.unitCost * other.quantity) / whole
            // A third of $10 three times over is $9.99…9, and an average that
            // comes out even without that last digit is the even one.
            let even = LotEngine.rounded(average.quantity, LotEngine.significantPlaces(of: average.quantity))
            if LotEngine.places(of: even) <= 20 {
                average = Amount(
                    quantity: even, commodity: average.commodity, commodityIsPrefix: average.commodityIsPrefix,
                )
            }
            return Pool(quantity: whole, cost: cost + other.cost, unitCost: average)
        }
    }

    /// The methods hledger 2.0 knows, as a `lots:` tag names them.
    static let methods: Set = [
        "FIFO", "LIFO", "HIFO", "AVERAGE", "SPECID", "FIFOALL", "LIFOALL", "HIFOALL", "AVERAGEALL",
    ]

    let journal: Journal
    var context: LotContext
    var held: [Holding: [HeldLot]] = [:]
    var pools: [Holding: Pool] = [:]
    /// Every lot made so far, by commodity, date and label, which hledger
    /// 2.0 keeps unique across accounts, and whether its label is one the
    /// engine gave it.
    var made: [String: Bool] = [:]
    /// How many lots were made with no label, by commodity and date.
    var unlabelled: [String: Int] = [:]
    /// The commodities and dates whose unlabelled lots are numbered,
    /// `"0001"`, `"0002"`: those with more than one (`process(_:)`).
    var numbered: Set<String> = []
    /// The number to try first for the next unlabelled lot of a commodity
    /// and date, every lower one being taken, so that numbering a day's
    /// lots does not count up from one for each.
    var nextNumber: [String: Int] = [:]
    var failures: [LotFailure] = []
    /// The places in `failures` of those a fee split off a transfer met,
    /// which hledger 2.0 disposes of before anything else in its entry.
    var feeFailures: Set<Int> = []
    private var gainAccountName: String?

    init(journal: Journal) {
        self.journal = journal
        context = LotContext(journal: journal)
    }

    /// The journal's entries with lots tracked, and what is wrong with them.
    ///
    /// hledger 2.0 numbers a lot by the whole journal: the first lot of a
    /// date is labelled `"0001"` once a later one, in another entry or
    /// account, shares its commodity and date. So a journal that makes two
    /// such lots is tracked twice, the second time with their labels known.
    static func process(_ journal: Journal) -> LotProcessing {
        var first = LotEngine(journal: journal)
        let processing = first.run()
        let numbered = Set(first.unlabelled.filter { $0.value > 1 }.keys)
        guard !numbered.isEmpty else { return processing }
        var second = LotEngine(journal: journal)
        second.numbered = numbered
        return second.run()
    }

    private mutating func run() -> LotProcessing {
        var entries = journal.transactions
        checkDeclarations()
        let tracksLots = !context.lotCommodities.isEmpty
            || entries.contains { $0.postings.contains { $0.costBasis != nil } }
        // A journal that writes no lot and tracks no commodity in lots has
        // nothing to process, and is put in order only to report a lot name
        // it gets wrong.
        guard tracksLots || entries.contains(where: { $0.postings.contains { $0.accountName.last == "}" } }) else {
            return LotProcessing(transactions: entries, failures: failures)
        }
        if tracksLots { checkGlobalMethods(entries) }
        let order = entries.indices.sorted { lhs, rhs in
            entries[lhs].date == entries[rhs].date ? lhs < rhs : entries[lhs].date < entries[rhs].date
        }
        for index in order {
            checkLotNames(of: entries[index])
            if tracksLots, let processed = process(entries[index]) { entries[index] = processed }
        }
        return LotProcessing(transactions: entries, failures: failures)
    }

    mutating func fail(
        _ kind: LotFailure.Kind, _ message: String, in entry: Transaction? = nil, at index: Int? = nil,
    ) {
        failures.append(LotFailure(transaction: entry, postingIndex: index, kind: kind, message: message))
    }

    // MARK: - Declarations

    /// Reports the `lots:` tags hledger 2.0 refuses: a value naming no
    /// method, an account's tag with no value, and `NONE` on a commodity,
    /// which only an account may say.
    private mutating func checkDeclarations() {
        for (_, tags) in CommodityAliases.commodityLines(of: journal) {
            for tag in tags where tag.name == "lots" {
                let value = tag.value.uppercased()
                if value == "NONE" {
                    fail(.noneOnCommodity, "lots: NONE is not supported on commodity declarations.")
                } else if !value.isEmpty, !Self.methods.contains(value) {
                    fail(.unknownMethod, "unrecognised lots: tag value \"\(tag.value)\".")
                }
            }
        }
        var seen: Set<String> = []
        for directive in journal.accountDirectives where seen.insert(directive.name).inserted {
            for tag in context.accounts.tags[directive.name] ?? [] where tag.name == "lots" {
                let value = tag.value.uppercased()
                if value.isEmpty {
                    fail(.methodWithoutValue, "An account lots: tag sets the disposal order for lot-tracked "
                        + "commodities there, so it needs a value")
                } else if value != "NONE", !Self.methods.contains(value) {
                    fail(.unknownMethod, "unrecognised lots: tag value \"\(tag.value)\".")
                }
            }
        }
    }

    /// The method lots of `holding` are taken by: the account's `lots:` tag,
    /// the nearest parent's, or the commodity's, FIFO where none names one.
    /// A value hledger does not know is reported once, by
    /// `checkDeclarations()`, and read as FIFO here.
    mutating func method(of holding: Holding) -> String {
        let value = methodTag(of: holding)?.value.uppercased() ?? ""
        return Self.methods.contains(value) ? value : "FIFO"
    }

    /// The `lots:` tag naming the method of `holding`, and where hledger 2.0
    /// says it comes from.
    private func methodTag(of holding: Holding) -> (value: String, source: String)? {
        if let (tag, account) = context.accounts.lotsTag(of: holding.account) {
            return (tag.value, "from account tag on \(account)")
        }
        let tag = context.accounts.commodityLots[holding.commodity]
        return tag.map { ($0.value, "from commodity tag on \(holding.commodity)") }
    }

    /// Reports each commodity one account takes by a global method,
    /// FIFOALL, LIFOALL, HIFOALL or AVERAGEALL, while another account
    /// holding it takes it by another method, which hledger 2.0 refuses:
    /// a global method orders the lots of every account as one.
    private mutating func checkGlobalMethods(_ entries: [Transaction]) {
        var accounts: [String: Set<String>] = [:]
        for entry in entries {
            for posting in entry.postings where isTracked(posting) {
                accounts[posting.amount.commodity, default: []].insert(posting.accountName)
            }
        }
        for (commodity, names) in accounts.sorted(by: { $0.key < $1.key }) {
            let holdings = names.sorted().map { Holding(account: $0, commodity: commodity) }
            let methods = holdings.map { method(of: $0) }
            guard let global = methods.firstIndex(where: { $0.hasSuffix("ALL") }),
                  methods.contains(where: { $0 != methods[global] }) else { continue }
            let source = methodTag(of: holdings[global])?.source ?? ""
            fail(.mixedGlobalMethod, "\(commodity) uses the global method \(methods[global]) (\(source)) in "
                + "\(holdings[global].account), but a different method elsewhere:")
        }
    }

    // MARK: - Lot names

    /// Reports each posting of `entry` booked to an account whose final
    /// part is in braces and no lot name, and each whose lot subaccount
    /// and the lot written after its amount give one part differently.
    private mutating func checkLotNames(of entry: Transaction) {
        for (index, posting) in entry.postings.enumerated() {
            let named = posting.writtenAccountName.flatMap(Transaction.lotSubaccount(of:))?.basis
            if let problem = Transaction.lotNameProblem(posting.accountName) {
                fail(.invalidLotName, problem, in: entry, at: index)
            } else if let named, let basis = posting.costBasis, basis.conflicts(with: named) {
                fail(.conflictingLotName, Self.conflict(basis, named), in: entry, at: index)
            }
        }
    }

    /// hledger 2.0's words for the first part a lot subaccount's name and
    /// the lot after the amount give differently.
    private static func conflict(_ basis: CostBasis, _ named: CostBasis) -> String {
        let (part, name, amount) = if let date = basis.date, let other = named.date, date != other {
            ("date", other.description, date.description)
        } else if let label = basis.label, let other = named.label, label != other {
            ("label", "\"\(other)\"", "\"\(label)\"")
        } else {
            ("cost", named.cost?.description ?? "", basis.cost?.description ?? "")
        }
        return "conflicting cost basis \(part): account name has \(name) but amount has \(amount)"
    }

    // MARK: - Gain account

    /// The account a generated gain posting goes to: the first account an
    /// `account` line declares a Gain account, else the first, by name, of
    /// the accounts declared or posted to whose name makes it one, else
    /// `revenues:gain`, as hledger 2.0 picks it.
    mutating func gainAccount() -> String {
        if let gainAccountName { return gainAccountName }
        let declared = journal.accountDirectives.map(\.name)
        let name = declared.first { context.accounts.types[$0] == .gain }
            ?? Set(declared + journal.transactions.flatMap { $0.postings.map(\.accountName) })
            .sorted()
            .first { context.accounts.type(of: $0) == .gain }
            ?? "revenues:gain"
        gainAccountName = name
        return name
    }
}
