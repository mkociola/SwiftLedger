import Foundation

extension LotEngine {
    /// A lot as hledger 2.0 quotes it: as written, or, for one a lot
    /// subaccount's name gives or one the engine made, in its parts, its
    /// cost shown as the journal writes it (`shown(_:places:)`).
    func text(_ selector: CostBasis) -> String {
        if let written = selector.written, written.hasPrefix("{") { return written }
        let cost = selector.cost.map { shown($0, places: selector.places) }
        let parts = [selector.date?.description, selector.label.map { "\"\($0)\"" }, cost]
        return "{" + parts.compactMap(\.self).joined(separator: ", ") + "}"
    }

    /// `amount` as hledger 2.0 shows it in a message: with the places it was
    /// written with, `places`, where it was written, `$50.0` and not `$50`,
    /// or else those it needs, at most eight for a cost worked out by
    /// dividing, `$33.33333333`; and with its commodity on the side and at
    /// the spacing the journal writes it, `EUR 52`.
    ///
    /// A `Decimal` keeps no places of its own, so `places` is the only way
    /// to know a file wrote `$50.0`.
    func shown(_ amount: Amount, places: Int? = nil) -> String {
        let number = shown(abs(amount.quantity), places: places)
        let sign = amount.quantity < 0 ? "-" : ""
        guard !amount.commodity.isEmpty else { return sign + number }
        guard amount.commodityIsPrefix else { return sign + number + " " + amount.commodity }
        // Only a failure is shown, so the files are searched only then.
        let format = journal.files.lazy.compactMap { $0.commodityFormats[amount.commodity] }.first
        let spaced = format?.separatesPrefixCommodity ?? false
        return amount.commodity + (spaced ? " " : "") + sign + number
    }

    /// `quantity`, unsigned, as `shown(_:places:)` shows an amount's.
    func shown(_ quantity: Decimal, places: Int? = nil) -> String {
        let needed = Self.places(of: quantity)
        let digits = places.map { max($0, needed) } ?? min(needed, 8)
        return CommodityFormat(fractionDigits: digits).render(Self.rounded(quantity, digits))
    }

    /// The most places `entry` writes the amounts of the postings at
    /// `indices` with, or `nil` where it writes none of them.
    func writtenPlaces(of indices: [Int], in entry: Transaction) -> Int? {
        guard let digits = entry.writtenDigits, digits.count == entry.postings.count else { return nil }
        return indices.compactMap { digits[$0].amount }.max()
    }

    /// Why `posting` makes no lot, having no cost and no price: hledger
    /// 2.0 names the lot annotation it writes, or, where it writes none,
    /// says only that the commodity is lotful.
    func noCost(_ posting: Posting) -> String {
        let commodity = posting.amount.commodity
        guard let written = posting.costBasis else {
            return "\(commodity) is lotful but this acquire posting has no cost basis or price."
        }
        return "This posting creates a new \(commodity) lot, but its lot annotation \(text(written)) has no cost, "
            + "and there is no price (@ or @@) to infer one from."
    }
}
