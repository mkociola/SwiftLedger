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
        if let written = basis.written { return written }
        if let named = Transaction.lotSubaccount(of: account), named.basis.isSameLot(as: basis) { return nil }
        let cost = basis.cost.map { unit in
            basis.isTotal ? format(unit * abs(posting.amount.quantity)) : format(unit)
        }
        let parts = [basis.date.map(\.description), basis.label.map { "\"\($0)\"" }, cost].compactMap(\.self)
        let body = parts.joined(separator: ", ")
        return basis.isTotal ? "{{\(body)}}" : "{\(body)}"
    }

    /// `price`, a cost per unit of `posting`'s amount, per unit of the
    /// amount as the file wrote it: per minute for `60 min @ $1`, which is
    /// booked as one hour at $60.
    func perWrittenUnit(_ price: Amount, of posting: Posting) -> Amount {
        guard let written = posting.writtenAmount, posting.amount.quantity != 0 else { return price }
        let units = written.quantity / posting.amount.quantity
        return Amount(
            quantity: price.quantity / units, commodity: price.commodity, commodityIsPrefix: price.commodityIsPrefix,
        )
    }
}
