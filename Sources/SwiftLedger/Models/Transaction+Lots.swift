import Foundation

extension Transaction {
    /// Refuses this entry as the replacement for `original` when it leaves
    /// out a lot `original` writes (`LedgerError.droppedCostBasis`): one
    /// written after an amount and not on any posting here, compared as the
    /// lot it names (`CostBasis.isSameLot(as:)`), or a lot subaccount's
    /// spelling no posting here keeps. Each lot is counted as often as it is
    /// written, so dropping one of two postings to a lot is caught too. A
    /// lot with another of its kind in its place, a cost or a date
    /// corrected, is no lot left out, and passes.
    func requireKeepsLots(of original: Transaction) throws {
        try Self.requireKept(
            original.postings.compactMap { $0.costBasis?.written == nil ? nil : $0.costBasis },
            among: postings.compactMap { posting in
                posting.lotName == nil || posting.costBasis?.written != nil ? posting.costBasis : nil
            },
            by: { $0.isSameLot(as: $1) }, naming: { $0.written ?? "" },
        )
        try Self.requireKept(
            original.postings.compactMap(\.lotName), among: postings.compactMap(\.lotName),
            by: ==, naming: { $0 },
        )
    }

    /// Refuses `kept` when it holds fewer of `written` than were written,
    /// counting a lot of its own that matches none of them as one put in
    /// the place of one that is gone.
    private static func requireKept<Lot>(
        _ written: [Lot], among kept: [Lot], by isSame: (Lot, Lot) -> Bool, naming name: (Lot) -> String,
    ) throws {
        var left = kept
        let dropped = written.filter { lot in
            guard let index = left.firstIndex(where: { isSame(lot, $0) }) else { return true }
            left.remove(at: index)
            return false
        }
        if dropped.count > left.count { throw LedgerError.droppedCostBasis(name(dropped[left.count])) }
    }
}

private extension Posting {
    /// The lot subaccount name the posting was written to, if it was.
    var lotName: String? {
        writtenAccountName.flatMap { Transaction.lotSubaccount(of: $0) == nil ? nil : $0 }
    }
}
