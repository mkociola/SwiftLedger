import Foundation

/// The lot a posting's amount belongs to, as hledger 2.0 writes it after the
/// amount: the date the lot was acquired, a label telling it from other lots
/// of that date, and what one unit of it cost.
///
/// hledger writes all three in braces, `10 AAPL {2026-01-15, "first", $50}`,
/// each part optional, and Ledger writes them apart, `10 AAPL {$50}
/// [2026-01-15] (first)`; a posting to a lot subaccount,
/// `Assets:Broker:{2026-01-15, $50}`, names its lot in the account instead.
/// Every spelling reads as this one value, and the spelling itself is kept
/// in `written`, so that an entry SwiftLedger rebuilds writes the lot back
/// the way the file wrote it.
///
/// A posting carries only what its file wrote. hledger fills in a lot it can
/// infer, the date of the entry, the cost an `@` states, the lot a disposal
/// takes from, and none of that is stored here: it is not in the file, and a
/// rebuilt entry that wrote it would read differently in hledger, which
/// checks a written basis where it infers a missing one.
public struct CostBasis: Sendable, Codable, Hashable {
    /// The date the lot was acquired, when the file writes one.
    public let date: JournalDate?
    /// The lot's label, when the file writes one: `first` for `"first"`,
    /// without the quotes, which are no part of it.
    public let label: String?
    /// What one unit of the lot cost, when the file writes a cost. A total,
    /// `{{$500}}` on ten units, is stored per unit, `$50`, as hledger stores
    /// it, and `isTotal` says how it was written.
    public let cost: Amount?
    /// Whether the cost was written as the lot's total, `{{…}}`, rather than
    /// per unit.
    public let isTotal: Bool
    /// The annotation as the file wrote it, every piece in the order it
    /// stood, `{$50} [2026-01-15] (first)` or `{2026-01-15, $50}`, or `nil`
    /// for a basis built in code or read from a lot subaccount's name, which
    /// writes it there.
    ///
    /// `JournalSerializer` writes it back verbatim on a rebuilt posting, so
    /// Ledger's spelling stays Ledger's and hledger's stays hledger's. It
    /// takes part in `==` as `Amount.commodityIsPrefix` does: two files that
    /// spell one lot differently hold two different postings.
    public internal(set) var written: String?
    /// The total a `{{…}}` lot was written with, and the units it was
    /// written against, for `total(of:)`.
    var total: Amount?
    var units: Decimal?
    /// The decimal places the file wrote the cost with, which `Decimal`
    /// normalises away: hledger 2.0 matches a lot's cost against a written
    /// cost at these places (`places(of:)`).
    var places: Int?

    /// A lot built in code, which no file wrote: `JournalSerializer` writes
    /// it in hledger's braces, `{2026-01-15, "first", $50}`, or with
    /// `isTotal` as the posting's units times `cost` in `{{…}}`. `cost` is
    /// per unit either way. The lot keeps no spelling and no written total,
    /// so it is not equal to the one a file reads, which keeps both: `==`
    /// compares how a lot is written as well as which lot it is.
    public init(date: JournalDate? = nil, label: String? = nil, cost: Amount? = nil, isTotal: Bool = false) {
        self.date = date
        self.label = label
        self.cost = cost
        self.isTotal = isTotal
    }

    /// What `quantity` units of the lot cost, in the cost's commodity, or
    /// `nil` when no cost is written.
    public func cost(of quantity: Decimal) -> Amount? {
        cost.map { $0 * quantity }
    }

    /// The total the file wrote for `quantity` units of a `{{…}}` lot, while
    /// `quantity` is the one it was written against, or `nil`. A total
    /// divided among three units repeats past the digits `cost` holds, so
    /// the units weigh in at the total itself: `3 ABC {{$100}}` costs $100,
    /// not 99.99…9.
    func total(of quantity: Decimal) -> Amount? {
        isTotal && units == abs(quantity) ? total : nil
    }

    /// This lot, written after an amount, with the parts `named`, the lot a
    /// lot subaccount's name gives, writes and it does not: `10 ABC {"y"}`
    /// posted to `a:{2024-01-10, $50}` is `{2024-01-10, "y", $50}`, as
    /// hledger 2.0 reads it. When the two give one part differently, hledger
    /// reads the amount's lot alone and reports the clash as a lot error
    /// (`Ledger.checkLots()`), and so does this.
    func filled(from named: CostBasis) -> CostBasis {
        guard !conflicts(with: named) else { return self }
        var filled = CostBasis(
            date: date ?? named.date, label: label ?? named.label, cost: cost ?? named.cost,
            isTotal: isTotal && cost != nil,
        )
        (filled.written, filled.total, filled.units) = (written, total, units)
        filled.places = cost == nil ? named.places : places
        return filled
    }

    /// The places the cost was written with take no part: `$50` and
    /// `$50.00` cost the same, as two amounts written so are the same.
    public static func == (lhs: CostBasis, rhs: CostBasis) -> Bool {
        lhs.date == rhs.date && lhs.label == rhs.label && lhs.cost == rhs.cost && lhs.isTotal == rhs.isTotal
            && lhs.written == rhs.written && lhs.total == rhs.total && lhs.units == rhs.units
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(date)
        hasher.combine(label)
        hasher.combine(cost)
        hasher.combine(written)
    }

    /// Whether this lot and `named`, a lot subaccount's, give one part
    /// differently.
    func conflicts(with named: CostBasis) -> Bool {
        func differ<T: Equatable>(_ lhs: T?, _ rhs: T?) -> Bool {
            guard let lhs, let rhs else { return false }
            return lhs != rhs
        }
        return differ(date, named.date) || differ(label, named.label)
            || differ(cost?.quantity, named.cost?.quantity) || differ(cost?.commodity, named.cost?.commodity)
    }

    /// Whether `other` names the same lot, whatever either's spelling: the
    /// same date, label and unit cost.
    func isSameLot(as other: CostBasis) -> Bool {
        date == other.date && label == other.label
            && cost?.quantity == other.cost?.quantity && cost?.commodity == other.cost?.commodity
    }
}
