// MARK: - Writing one posting of a rebuilt entry

import Foundation

extension JournalSerializer {
    func serializePosting(
        _ posting: Posting,
        formats: [String: CommodityFormat],
        declared: JournalStyleCollector,
        alignment: AmountAlignment,
        indent: String,
    ) -> String {
        var line = indent

        if let postingStatus = posting.status, postingStatus != .unmarked {
            line += "\(postingStatus.rawValue) "
        }

        let name = declared.accountNames.spelling(of: posting.accountName, written: posting.writtenAccountName)
        line += posting.kind.delimited(name)

        let amountStr = formatPostingAmount(posting, name: name, formats: formats, declared: declared)
        // Pad to the journal's own margin, two spaces at minimum, since one
        // is not enough to separate an account name from an amount.
        let padding: Int = switch alignment {
        case let .start(column): column - line.count
        case let .end(column): column - line.count - amountStr.count
        }
        if !amountStr.isEmpty {
            line += String(repeating: " ", count: max(2, padding))
            line += amountStr
        }

        if let comment = posting.comment {
            line += "  ; \(comment)"
        }

        return line
    }

    /// The whole amount field of a posting: the amount, then whatever lot,
    /// price and balance assertion it carries, in the order ledger writes
    /// them, `AMOUNT {LOT} @ PRICE = ASSERTION`, canonically spaced, with
    /// the assertion's own operator. A gain posting that elided its amount
    /// writes none (`Posting.isElidedGain`).
    private func formatPostingAmount(
        _ posting: Posting, name: String, formats: [String: CommodityFormat], declared: JournalStyleCollector,
    ) -> String {
        guard !posting.isElidedGain else { return "" }
        let format = { formatAmount($0, formats: formats, declared: declared) }
        // A price is written at the places the file wrote it with, which is
        // what hledger 2.0 costs a lot at (`Posting.priceDigits`).
        let cost = { formatAmount($0, formats: formats, declared: declared, places: posting.priceDigits) }
        if let assigned = Self.assignedField(posting, format: format) { return assigned }
        var field = format(posting.writtenAmount ?? posting.amount)
        let account = declared.accountNames.booked(name)
        let lot = lotAnnotation(of: posting, booking: account, format: format)
        // A Ledger label `(@)` in front of a cost is read as its virtual
        // cost, so a lot that writes one goes after the cost, where it read.
        let lotAfterCost = lot.map { $0.contains("(@)") || $0.contains("(@@)") } ?? false
        if let lot, !lotAfterCost { field += " \(lot)" }
        switch posting.price {
        case nil: break
        case let .perUnit(price): field += " @ \(cost(perWrittenUnit(price, of: posting)))"
        case let .total(price): field += " @@ \(cost(price))"
        }
        if let lot, lotAfterCost { field += " \(lot)" }
        if let assertion = posting.balanceAssertion {
            field += " \(posting.balanceAssertionOperator.rawValue) \(format(assertion))"
        }
        return field
    }
}
