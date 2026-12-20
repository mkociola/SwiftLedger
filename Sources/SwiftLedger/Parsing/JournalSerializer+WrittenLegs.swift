// MARK: - The lines a rebuilt entry leaves the amount out of

import Foundation

extension JournalSerializer {
    /// How one posting of a rebuilt entry goes onto the page: `posting` on
    /// a line of its own, with no amount when `isElided`, or, when it is
    /// `nil`, on the line of a posting beside it, which then carries the
    /// comment lines written under any of them.
    struct WrittenLeg {
        var posting: Posting?
        var isElided = false
    }

    /// What each posting of `transaction`, a rebuilt entry, is written as,
    /// index for index.
    ///
    /// A posting the file left without an amount (`Posting.isElided`) is
    /// written without one again, the postings one such line was read as
    /// under its first, when the next parse fills in the amounts they hold
    /// (`infersElided`). The amount is one nobody wrote: it may hold more
    /// digits than the entry's written amounts balance at, as the sixth of
    /// an hour does that ten minutes are booked as under a unit alias, and
    /// hledger refuses the entry it is written out in.
    ///
    /// The postings a balance assignment's line was read as
    /// (`Posting.isAssigned`) are written as that line: the last of them,
    /// which holds the assertion, with the comment the first one took from
    /// the line, and the amount field `assignedField(_:format:)` gives.
    static func writtenLegs(of transaction: Transaction, lots: LotContext) -> [WrittenLeg] {
        let postings = transaction.postings
        let elides = infersElided(postings, lots: lots)
        return postings.indices.map { index in
            var posting = postings[index]
            if elides, let leg = elidedLeg(at: index, of: postings) {
                guard leg == .first else { return WrittenLeg(posting: nil, isElided: true) }
                let line = postings[index...].prefix { $0.isElided && $0.kind == posting.kind }
                posting.trailingComments = line.flatMap(\.trailingComments)
                return WrittenLeg(posting: posting, isElided: true)
            }
            guard let line = assignedLine(holding: index, in: postings) else { return WrittenLeg(posting: posting) }
            guard index == line.upperBound else { return WrittenLeg(posting: nil) }
            posting.comment = postings[line.lowerBound].comment
            posting.trailingComments = postings[line].flatMap(\.trailingComments)
            return WrittenLeg(posting: posting)
        }
    }

    /// Whether the next parse reads `postings`, with the lines that elided
    /// an amount written without one again, as the amounts they hold now.
    ///
    /// It does while the entry is as it was read. An edit may leave it
    /// balanced another way, a cost taken off the other posting, say, so
    /// that the two commodities are an exchange: the elided line would then
    /// be filled with another amount than the entry holds, and every
    /// amount is written out instead. The parser itself is asked, so the
    /// answer is its own. Balancing asks too, of an entry built in code
    /// (`TransactionBalancing.asRebuilt(_:lots:)`).
    static func infersElided(_ postings: [Posting], lots: LotContext) -> Bool {
        guard postings.contains(where: \.isElided) else { return false }
        var raws: [JournalParser.RawPosting] = []
        for (index, posting) in postings.enumerated() {
            let leg = elidedLeg(at: index, of: postings)
            if leg == .continued { continue }
            raws.append(JournalParser.RawPosting(
                accountName: posting.accountName, kind: posting.kind,
                amount: leg == .first || posting.isElidedGain ? nil : posting.amount,
                price: posting.price, costBasis: posting.costBasis, lineNumber: 0,
            ))
        }
        // The year dates a split line by its comments, and these carry none.
        guard let read = try? JournalParser().resolveElisions(raws, year: 2000, lots: lots).postings,
              read.count == postings.count else { return false }
        return zip(read, postings).allSatisfy { read, held in
            read.amount.quantity == held.amount.quantity && read.amount.commodity == held.amount.commodity
        }
    }

    /// The postings one balance assignment's line was read as, `index`
    /// among them: assigned ones in a row, to one account, the last of
    /// which holds the assertion. `nil` for any other posting, and for one
    /// whose line lost the posting holding its assertion to an edit, which
    /// is then written as the amount it holds. The lot engine reads them
    /// as one posting too, as hledger 2.0 does (`LotEngine.lines(of:)`).
    static func assignedLine(holding index: Int, in postings: [Posting]) -> ClosedRange<Int>? {
        let posting = postings[index]
        guard posting.isAssigned else { return nil }
        let isLeg = { (other: Posting) in
            other.isAssigned && other.kind == posting.kind && other.accountName == posting.accountName
                && other.writtenAccountName == posting.writtenAccountName
        }
        var end = index
        while postings[end].balanceAssertion == nil {
            end += 1
            guard end < postings.count, isLeg(postings[end]) else { return nil }
        }
        var start = index
        while start > 0, isLeg(postings[start - 1]), postings[start - 1].balanceAssertion == nil {
            start -= 1
        }
        return start ... end
    }
}
