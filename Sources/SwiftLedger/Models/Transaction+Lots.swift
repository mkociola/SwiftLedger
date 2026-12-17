import Foundation

extension Transaction {
    /// Refuses this entry as the replacement for `original` when it leaves
    /// out a lot `original` writes (`LedgerError.droppedCostBasis`): one
    /// written after an amount and not on any posting here, compared as the
    /// lot it names (`CostBasis.isSameLot(as:)`), or a lot subaccount's
    /// spelling no posting here keeps. Each lot is counted as often as it is
    /// written, so dropping one of two postings to a lot is caught too.
    func requireKeepsLots(of original: Transaction) throws {
        var bases = postings.compactMap(\.costBasis)
        for basis in original.postings.compactMap(\.costBasis) where basis.written != nil {
            guard let kept = bases.firstIndex(where: basis.isSameLot) else {
                throw LedgerError.droppedCostBasis(basis.written ?? "")
            }
            bases.remove(at: kept)
        }
        var names = postings.compactMap(\.writtenAccountName)
        let written = original.postings.compactMap(\.writtenAccountName)
        for name in written where Transaction.lotSubaccount(of: name) != nil {
            guard let kept = names.firstIndex(of: name) else { throw LedgerError.droppedCostBasis(name) }
            names.remove(at: kept)
        }
    }
}
