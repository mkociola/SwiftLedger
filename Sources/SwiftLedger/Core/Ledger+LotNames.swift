import Foundation

/// A posting booked to an account whose final part is in braces and is not
/// a lot subaccount name, `Assets:{foo}`, or to a lot subaccount whose lot
/// the amount's own annotation gives differently.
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
    /// out. A lot subaccount whose name and the lot written after the
    /// amount give one part differently, `a:{2024-01-10, $50}  10 ABC
    /// {$60}`, is a lot error to hledger 2.0 too.
    func checkLotNames() -> [LotNameFailure] {
        journal.transactions.flatMap { transaction in
            transaction.postings.indices
                .filter { index in
                    let posting = transaction.postings[index]
                    let named = posting.writtenAccountName.flatMap(Transaction.lotSubaccount(of:))
                    return Transaction.hasInvalidLotPart(posting.accountName)
                        || named.map { posting.costBasis?.conflicts(with: $0.basis) == true } == true
                }
                .map { LotNameFailure(transaction: transaction, postingIndex: $0) }
        }
    }
}
