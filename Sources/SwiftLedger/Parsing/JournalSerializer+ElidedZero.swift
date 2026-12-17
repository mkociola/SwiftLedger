// MARK: - A posting written with no amount

import Foundation

extension JournalSerializer {
    /// The line of a posting of a rebuilt entry written with no amount: its
    /// status, its name and its comment.
    static func elidedLine(_ posting: Posting, declared: JournalStyleCollector, indent: String) -> String {
        let status = posting.status.map { $0 == .unmarked ? "" : "\($0.rawValue) " } ?? ""
        let name = declared.accountNames.spelling(of: posting.accountName, written: posting.writtenAccountName)
        return indent + status + posting.kind.delimited(name) + (posting.comment.map { "  ; \($0)" } ?? "")
    }
}
