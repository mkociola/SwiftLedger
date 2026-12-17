import Foundation

/// hledger 2.0's lot tracking, run over a whole journal to derive the
/// entries `Ledger` reports on and the lot errors `Ledger.checkLots()`
/// reports (issue #151).
///
/// Lots are tracked entry by entry in the order hledger tracks them, by date
/// and then in the order the entries are read, an included file's at its
/// `include` line, which is the order `Journal.transactions` lists them in.
/// Each entry holding a lot posting comes out as hledger's `print -x` shows
/// it: an acquisition with its lot dated and costed, a disposal with the lot
/// it took from, split per lot where it took from several, its price where
/// the other postings imply one, and the gain it realises, filled in or
/// generated. The entry keeps the postings its file writes
/// (`Transaction.writtenPostings`), so nothing inferred is ever written.
///
/// Some of hledger's lot tracking is not built yet: transfers between
/// accounts, short lots in a liability, the AVERAGE and `*ALL` methods and
/// automatic labels. An entry that needs one is left as its file writes it
/// and reported as `LotFailure.Kind.notYetSupported`, so that it shows up
/// rather than reading differently in silence.
struct LotEngine {
    /// Where lots are held: one account's units of one commodity.
    struct Holding: Hashable {
        var account: String
        var commodity: String
    }

    /// One lot an account holds: the lot, dated and costed, and its units.
    struct HeldLot {
        var basis: CostBasis
        var quantity: Decimal
    }

    /// The methods hledger 2.0 knows, as a `lots:` tag names them.
    static let methods: Set = [
        "FIFO", "LIFO", "HIFO", "AVERAGE", "SPECID", "FIFOALL", "LIFOALL", "HIFOALL", "AVERAGEALL",
    ]

    let journal: Journal
    var context: LotContext
    var held: [Holding: [HeldLot]] = [:]
    /// Every lot made so far, by commodity, date and label, which hledger
    /// 2.0 keeps unique across accounts.
    var made: Set<String> = []
    var failures: [LotFailure] = []
    private var gainAccountName: String?

    init(journal: Journal) {
        self.journal = journal
        context = LotContext(journal: journal)
    }

    static func process(_ journal: Journal) -> LotProcessing {
        var entries = journal.transactions
        var engine = LotEngine(journal: journal)
        engine.checkDeclarations()
        let tracksLots = !engine.context.lotCommodities.isEmpty
            || entries.contains { $0.postings.contains { $0.costBasis != nil } }
        // A journal that writes no lot and tracks no commodity in lots has
        // nothing to process, and is put in order only to report a lot name
        // it gets wrong.
        guard tracksLots || entries.contains(where: { $0.postings.contains { $0.accountName.last == "}" } }) else {
            return LotProcessing(transactions: entries, failures: engine.failures)
        }
        let order = entries.indices.sorted { lhs, rhs in
            entries[lhs].date == entries[rhs].date ? lhs < rhs : entries[lhs].date < entries[rhs].date
        }
        for index in order {
            engine.checkLotNames(of: entries[index])
            if tracksLots, let processed = engine.process(entries[index]) { entries[index] = processed }
        }
        return LotProcessing(transactions: entries, failures: engine.failures)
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
            for tag in context.accounts.declaredTags(of: directive.name) where tag.name == "lots" {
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
        let account = context.accounts.tags(of: holding.account).last { $0.name == "lots" && !$0.value.isEmpty }
        let commodity = context.accounts.tags(ofCommodity: holding.commodity).last { $0.name == "lots" }
        let value = (account ?? commodity)?.value.uppercased() ?? ""
        return Self.methods.contains(value) ? value : "FIFO"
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
        let name = declared.first { context.accounts.declaredType(of: $0) == .gain }
            ?? Set(declared + journal.transactions.flatMap { $0.postings.map(\.accountName) })
            .sorted()
            .first { context.accounts.type(of: $0) == .gain }
            ?? "revenues:gain"
        gainAccountName = name
        return name
    }
}
