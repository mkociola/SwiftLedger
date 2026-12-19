// MARK: - The account a balance assignment measures a posting in

import Foundation

extension JournalParser {
    /// The account a balance assignment counts a posting in: the one it is
    /// booked in, or, where its line names a lot subaccount, that
    /// subaccount. hledger 2.0 computes an assignment before it tracks lots,
    /// by the names lines write, so one to `assets:a:{2026-01-01, $10}`
    /// measures only the postings that name it, and none that write the lot
    /// after an amount in `assets:a`.
    static func measuredAccount(_ booked: String, written: String?) -> String {
        guard let written, Transaction.lotSubaccount(of: written) != nil,
              let colon = written.lastIndex(of: ":") else { return booked }
        return booked + written[colon...]
    }
}

extension JournalParser.RawPosting {
    var measuredAccount: String {
        JournalParser.measuredAccount(accountName, written: writtenAccountName)
    }
}

extension Posting {
    var measuredAccount: String {
        JournalParser.measuredAccount(accountName, written: writtenAccountName)
    }
}
