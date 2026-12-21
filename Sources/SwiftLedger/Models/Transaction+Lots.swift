import Foundation

extension Transaction {
    /// This entry as its file writes it: itself, or the entry an entry
    /// `Ledger` derived came from.
    var asWritten: Transaction {
        guard let writtenPostings else { return self }
        var copy = self
        copy.postings = writtenPostings
        copy.writtenPostings = nil
        return copy
    }

    /// `postings` with each posting `Ledger` derived put back as its file
    /// wrote it (`LotOrigin`): the postings one written posting was read
    /// as become that posting again, and a gain posting `Ledger` made up is
    /// left out. Where some of them are gone, each left is the written
    /// posting with its own amount. The other postings of a line the lot
    /// engine kept one of (`LotOrigin.before`) are put back beside it, once,
    /// however an edit split up its pieces. Any other posting is kept as it
    /// is.
    static func written(_ postings: [Posting]) -> [Posting] {
        var written: [Posting] = []
        var restored: Set<ObjectIdentifier> = []
        var start = postings.startIndex
        while start < postings.endIndex {
            let posting = postings[start]
            guard let origin = posting.lotReading?.origin else {
                if !posting.isGenerated { written.append(posting) }
                start += 1
                continue
            }
            let end = postings[start...].firstIndex { $0.lotReading?.origin !== origin } ?? postings.endIndex
            let parts = end - start == origin.count ? [origin.posting] : postings[start ..< end].map { piece in
                var part = origin.posting
                (part.amount, part.writtenAmounts, part.expressionLine) = (piece.amount, nil, nil)
                (part.isElided, part.isElidedGain) = (false, false)
                if case .total = part.price { part.price = nil }
                return part
            }
            let isFirst = restored.insert(ObjectIdentifier(origin)).inserted
            written += isFirst ? origin.before + parts + origin.after : parts
            start = end
        }
        return written
    }

    /// Refuses this entry as the replacement for `original` when it leaves
    /// out a lot `original` writes (`LedgerError.droppedCostBasis`): one
    /// written after an amount and not on any posting here, compared as the
    /// lot it names (`CostBasis.isSameLot(as:)`), or a lot subaccount's
    /// spelling no posting here keeps. Each lot is counted as often as it is
    /// written, so dropping one of two postings to a lot is caught too. A
    /// lot with another of its kind in its place, a cost or a date
    /// corrected, is no lot left out, and passes. `LedgerManager.replace`
    /// skips this check for a caller that drops a lot on purpose
    /// (`allowingDroppedLots`).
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

extension JournalItem {
    /// This item as a file writes it: an entry `Ledger` derived by tracking
    /// lots goes into a journal as the entry it was derived from
    /// (`Transaction.asWritten`), so nothing the lot engine inferred is ever
    /// written to a file.
    var asWritten: JournalItem {
        guard case let .transaction(transaction) = self, transaction.writtenPostings != nil else { return self }
        return .transaction(transaction.asWritten)
    }
}
