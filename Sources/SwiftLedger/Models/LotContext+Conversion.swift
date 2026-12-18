import Foundation

extension LotContext {
    /// `postings` with no cost on a posting whose conversion the entry also
    /// writes out as equity conversion postings, which hledger 2.0 reads as
    /// the manual's "Combining costs and equity conversion postings" says:
    /// two postings to Conversion accounts, next to one another, one taking
    /// the posting's units and the other giving its cost, to the places the
    /// conversion posting writes. The cost is then said twice, and the entry
    /// balances by the conversion postings alone, so `€100 @ $1.35` beside
    /// `$135` and `€-100` to `equity:conversion` and `$-135` balances. Each
    /// pair records one cost. A lot sold at a price is read the same way,
    /// `-4 AAPL {} @ $150` beside `4 AAPL` and `$-600`: the entry balances,
    /// and the price still decides the gain the lot realises.
    mutating func withoutRedundantCosts(_ postings: [Posting], places: [Int]?) -> [Posting] {
        guard postings.contains(where: { $0.price != nil }) else { return postings }
        var isConversion = postings.map { $0.price == nil && type(of: $0) == .conversion }
        var result = postings
        for index in postings.indices where postings[index].price != nil && postings[index].kind != .virtual {
            let posting = postings[index]
            let pair = postings.indices.dropLast().first { first in
                let (one, other) = (postings[first], postings[first + 1])
                guard isConversion[first], isConversion[first + 1], one.kind == posting.kind,
                      other.kind == posting.kind else { return false }
                let written = [first, first + 1].map {
                    places?[$0] ?? LotEngine.places(of: postings[$0].amount.quantity)
                }
                return [(one, other, written), (other, one, [written[1], written[0]])].contains { units, cost, places in
                    Self.records(units.amount, posting.amount * -1, places: places[0])
                        && Self.records(cost.amount, posting.atCost, places: places[1])
                }
            }
            guard let pair else { continue }
            isConversion[pair] = false
            isConversion[pair + 1] = false
            result[index].price = nil
        }
        return result
    }

    /// Whether `written`, a conversion posting's amount, is `amount` to the
    /// places it is written to, trailing zeros included: hledger 2.0 holds
    /// `$135.00` to the cent, and `$135` to the dollar.
    private static func records(_ written: Amount, _ amount: Amount, places: Int) -> Bool {
        guard written.commodity == amount.commodity else { return false }
        return abs(written.quantity - amount.quantity) * 2 <= Decimal(sign: .plus, exponent: -places, significand: 1)
    }
}
