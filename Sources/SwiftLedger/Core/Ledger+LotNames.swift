import Foundation

/// A posting booked to an account whose final part is in braces and is not
/// a lot subaccount name, `Assets:{foo}`.
public struct LotNameFailure: Sendable, Hashable {
    /// The entry the posting is in.
    public let transaction: Transaction
    /// Which of `transaction.postings` it is.
    public let postingIndex: Int
}

public extension Ledger {
    /// Every posting, in file order, booked to an account whose final part
    /// is in braces and does not hold a lot name, `DATE, "LABEL", COST`.
    ///
    /// hledger 2.0 reserves that part for lot subaccounts and refuses such a
    /// file as a lot error, which its `-I` flag skips. The parser loads it,
    /// as `hledger -I` does and as it loads a failing balance assertion, so
    /// that an editor can still open the file; this is how the app finds
    /// out.
    func checkLotNames() -> [LotNameFailure] {
        journal.transactions.flatMap { transaction in
            transaction.postings.indices
                .filter { Transaction.hasInvalidLotPart(transaction.postings[$0].accountName) }
                .map { LotNameFailure(transaction: transaction, postingIndex: $0) }
        }
    }
}
