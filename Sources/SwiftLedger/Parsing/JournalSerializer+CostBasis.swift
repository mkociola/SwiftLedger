// MARK: - Writing the lot a posting's amount belongs to

import Foundation

extension JournalSerializer {
    /// What to write after a posting's amount for its lot, or `nil` for
    /// nothing.
    ///
    /// A lot the file wrote after the amount is written back as the file
    /// wrote it (`CostBasis.written`), Ledger's spelling kept. One the
    /// account's name supplies, `account` being the name the written
    /// spelling books, is written there and not again. Any other, built in code, is written
    /// in hledger's spelling, `{DATE, "LABEL", COST}`, or `{{…}}` with the
    /// lot's total cost.
    func lotAnnotation(of posting: Posting, booking account: String, format: (Amount) -> String) -> String? {
        guard let basis = posting.costBasis else { return nil }
        // A `{{…}}` total holds for the units it was written against, and
        // one whose units changed is written afresh, at the cost per unit.
        // On no units a total is read as the cost of one, as hledger 2.0
        // reads it, so it is kept as written, and written afresh per unit:
        // as a total it would be the cost times nothing.
        let units = abs(posting.amount.quantity)
        let holds = !basis.isTotal || basis.total(of: units) != nil || units == 0 && basis.units == nil
        if let written = basis.written, holds { return written }
        if let named = Transaction.lotSubaccount(of: account), named.basis.isSameLot(as: basis) { return nil }
        let isTotal = basis.isTotal && units != 0
        let cost = basis.cost.map { isTotal ? format(Self.total($0, times: units)) : format($0) }
        let parts = [basis.date.map(\.description), basis.label.map { "\"\($0)\"" }, cost].compactMap(\.self)
        let body = parts.joined(separator: ", ")
        return isTotal ? "{{\(body)}}" : "{\(body)}"
    }

    /// `unit` times `units`, to 34 significant digits. A `{{…}}` total is
    /// held per unit, and one divided among three units repeats past the
    /// 38 digits a `Decimal` holds, so multiplied back it falls short in the
    /// last of them: `{{$100}}` on 3 units would be written
    /// `{{$99.99…9}}`. A total a file writes has far fewer digits.
    static func total(_ unit: Amount, times units: Decimal) -> Amount {
        var product = unit.quantity * units
        var exact = product
        let magnitude = abs(product)
        let integerDigits = max(0, "\(magnitude.significand)".count + magnitude.exponent)
        NSDecimalRound(&product, &exact, max(0, 34 - integerDigits), .plain)
        return Amount(quantity: product, commodity: unit.commodity, commodityIsPrefix: unit.commodityIsPrefix)
    }

    /// `price`, a cost per unit of `posting`'s amount, per unit of the
    /// amount as the file wrote it: per minute for `60 min @ $1`, which is
    /// booked as one hour at $60.
    func perWrittenUnit(_ price: Amount, of posting: Posting) -> Amount {
        guard let written = posting.writtenAmount, posting.amount.quantity != 0 else { return price }
        let units = written.quantity / posting.amount.quantity
        return price / units
    }
}
