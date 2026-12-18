// MARK: - A posting written with no amount

import Foundation

extension JournalSerializer {
    /// Whether `posting` of a rebuilt entry is written with no amount.
    ///
    /// A posting to a lot subaccount that holds no lot elided its amount,
    /// since the name gives a lot to any amount written beside it, and is
    /// written with none again while it is the only one in its group.
    static func writesElided(_ posting: Posting, among postings: [Posting], declared _: JournalStyleCollector) -> Bool {
        isUnlotted(posting) && posting.price == nil && posting.balanceAssertion == nil
            && postings.count { $0.kind == posting.kind && isUnlotted($0) && $0.balanceAssertion == nil } == 1
    }

    /// The line of a posting `writesElided(_:among:declared:)` says is
    /// written with no amount: its status, its name and its comment.
    static func elidedLine(_ posting: Posting, declared: JournalStyleCollector, indent: String) -> String {
        let status = posting.status.map { $0 == .unmarked ? "" : "\($0.rawValue) " } ?? ""
        let name = declared.accountNames.spelling(of: posting.accountName, written: posting.writtenAccountName)
        return indent + status + posting.kind.delimited(name) + (posting.comment.map { "  ; \($0)" } ?? "")
    }

    /// The amount field of a posting to a lot subaccount that holds no lot
    /// and asserts a balance: the assertion alone, which assigns the amount,
    /// as the parser read it, or `nil` for any other posting.
    ///
    /// The name gives a lot to an amount written beside it, so an amount
    /// assigned to such an account is assigned again, the only way hledger
    /// 2.0 reads it with no lot.
    static func assignedField(_ posting: Posting, format: (Amount) -> String) -> String? {
        guard isUnlotted(posting), let assertion = posting.balanceAssertion else { return nil }
        return "\(posting.balanceAssertionOperator.rawValue) \(format(assertion))"
    }

    private static func isUnlotted(_ posting: Posting) -> Bool {
        posting.costBasis == nil && posting.writtenAccountName.flatMap(Transaction.lotSubaccount(of:)) != nil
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
        let posting = postings[index]
        guard posting.isElided else { return nil }
        let legs = postings.indices.filter { postings[$0].isElided && postings[$0].kind == posting.kind }
        guard let first = legs.first, legs == Array(first ..< first + legs.count),
              legs.allSatisfy({ leg in
                  postings[leg].accountName == posting.accountName
                      && postings[leg].writtenAccountName == posting.writtenAccountName
                      && postings[leg].price == nil && postings[leg].balanceAssertion == nil
              })
        else { return nil }
        return index == first ? .first : .continued
    }

    /// A posting's place in a line written with no amount.
    enum ElidedLeg {
        case first
        case continued
    }
}
