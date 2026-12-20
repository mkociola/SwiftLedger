// MARK: - A zero in no commodity under a D line

import Foundation

extension JournalSerializer {
    /// Whether `posting` of a rebuilt entry is written with no amount: a
    /// zero in no commodity, with no cost or assertion, where a `D` line is
    /// in force.
    ///
    /// Such a zero is what an elided posting reads as when its group holds
    /// no amount, `(Budget:Food)` with nothing after it, say. Written as a
    /// bare `0` under a `D` line, it read back as a zero in the `D` line's
    /// commodity, which hledger reads it as too, and an edit had moved the
    /// posting into a commodity nobody wrote. Elided again it reads back as
    /// it was read. That holds when it is the only zero in no commodity in its
    /// group, since every other amount is written and the group balances; a
    /// parenthesised posting is a group of its own.
    ///
    /// A posting to a lot subaccount that holds no lot elided its amount too,
    /// since the name gives a lot to any amount written beside it, and is
    /// written with none again while it is the only one in its group.
    static func writesElided(_ posting: Posting, among postings: [Posting], declared: JournalStyleCollector) -> Bool {
        if isUnlotted(posting) {
            return posting.price == nil && posting.balanceAssertion == nil
                && postings.count { $0.kind == posting.kind && isUnlotted($0) && $0.balanceAssertion == nil } == 1
        }
        guard declared.defaultCommodity != nil, isBareZero(posting),
              posting.price == nil, posting.balanceAssertion == nil
        else { return false }
        return posting.kind == .virtual || postings.count { $0.kind == posting.kind && isBareZero($0) } == 1
    }

    /// The line of a posting `writesElided(_:among:declared:)` says is
    /// written with no amount: its status, its name and its comment.
    static func elidedLine(_ posting: Posting, declared: JournalStyleCollector, indent: String) -> String {
        let status = posting.status.map { $0 == .unmarked ? "" : "\($0.rawValue) " } ?? ""
        let name = declared.accountNames.spelling(of: posting.accountName, written: posting.writtenAccountName)
        return indent + status + posting.kind.delimited(name) + (posting.comment.map { "  ; \($0)" } ?? "")
    }

    /// The amount field of a posting a balance assignment computed, or of
    /// one to a lot subaccount that holds no lot and asserts a balance: the
    /// assertion alone, which assigns the amount, as the parser read it, or
    /// `nil` for any other posting.
    ///
    /// An assignment written as the amount it came to is frozen there, and
    /// no longer follows the entries above it, as hledger reads the line
    /// the file wrote (`Posting.isAssigned`). The cost an assignment wrote
    /// after its balance, `= 4 ABC @ $70`, is on the posting that holds the
    /// balance as its amount, and is written back there. A lot subaccount's
    /// name gives a lot to an amount written beside it, so an amount
    /// assigned to such an account is assigned again, the only way hledger
    /// 2.0 reads it with no lot.
    static func assignedField(_ posting: Posting, format: (Amount) -> String) -> String? {
        guard isUnlotted(posting) || posting.isAssigned, let assertion = posting.balanceAssertion else { return nil }
        let field = "\(posting.balanceAssertionOperator.rawValue) \(format(assertion))"
        guard posting.isAssigned, posting.amount == assertion, let price = posting.price else { return field }
        if case .total = price { return field + " @@ \(format(price.amount))" }
        return field + " @ \(format(price.amount))"
    }

    private static func isUnlotted(_ posting: Posting) -> Bool {
        posting.costBasis == nil && posting.writtenAccountName.flatMap(Transaction.lotSubaccount(of:)) != nil
    }

    private static func isBareZero(_ posting: Posting) -> Bool {
        posting.amount.commodity.isEmpty && posting.amount.isZero
    }

    /// Where `postings[index]` stands in the line of an entry holding a lot
    /// that the file wrote with no amount (`Posting.isElided`): the line's
    /// first posting, written as the line with no amount again, a further
    /// one the line was read as in another commodity, which the line covers,
    /// or `nil` for any other posting.
    ///
    /// The line is written so while it is the one line of its group that
    /// elided its amount, all its postings together, to one account and
    /// with no price or assertion: the next parse then fills in what the
    /// rest of the group leaves, which is what they hold, since the entry
    /// balances. Otherwise each is written with its amount.
    static func elidedLeg(at index: Int, of postings: [Posting]) -> ElidedLeg? {
        elidedLine(holding: index, of: postings).map { index == $0.lowerBound ? .first : .continued }
    }

    /// The postings the line of `postings` that wrote no amount was read
    /// as, `index` among them, where `elidedLeg(at:of:)` writes them as one
    /// line again; `nil` for any other posting. The lot engine reads them
    /// as one posting too, as hledger 2.0 does (`LotEngine.lines(of:)`).
    static func elidedLine(holding index: Int, of postings: [Posting]) -> ClosedRange<Int>? {
        let posting = postings[index]
        guard posting.isElided else { return nil }
        let legs = postings.indices.filter { postings[$0].isElided && postings[$0].kind == posting.kind }
        guard let first = legs.first, let last = legs.last, legs == Array(first ... last),
              legs.allSatisfy({ leg in
                  postings[leg].accountName == posting.accountName
                      && postings[leg].writtenAccountName == posting.writtenAccountName
                      && postings[leg].price == nil && postings[leg].balanceAssertion == nil
              })
        else { return nil }
        return first ... last
    }

    /// A posting's place in a line written with no amount.
    enum ElidedLeg {
        case first
        case continued
    }
}
