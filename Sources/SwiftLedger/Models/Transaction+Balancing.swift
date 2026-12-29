import Foundation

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
        if case let .unbalanced(residuals) = verdicts.real, let first = residuals.first {
            if !elidesGain(postings, written: written, formats: formats, lots: lots) {
                throw LedgerError.unbalancedTransaction(commodity: first.commodity, imbalance: first.quantity)
            }
        }
        if case let .unbalanced(residuals) = verdicts.bracketed, let first = residuals.first {
            throw LedgerError.unbalancedBracketedPostings(
                commodity: first.commodity, imbalance: first.quantity,
            )
        }
    }

    /// Whether `postings` elide the gain of a disposal among them. A posting
    /// keeps its mark (`Posting.isElidedGain`) when it is reused in an entry
    /// that disposes of nothing, and no gain takes what is left there.
    private static func elidesGain(
        _ postings: [Posting], written: [WrittenDigits]?, formats: [String: CommodityFormat]?, lots: LotContext,
    ) -> Bool {
        guard postings.contains(where: \.isElidedGain) else { return false }
        var lots = lots
        return TransactionBalancing.gains(in: postings, written: written, formats: formats, lots: &lots)
            .contains { postings[$0].isElidedGain }
    }
}
