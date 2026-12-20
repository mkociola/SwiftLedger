// MARK: - Encoding and decoding a transaction

import Foundation

public extension Transaction {
    /// The encoded shape of a transaction. `sourceText` is deliberately absent:
    /// it describes one file's layout, not the event, and a decoded transaction
    /// is meant to be formatted rather than to replay lines from elsewhere.
    private enum CodingKeys: String, CodingKey {
        case id, date, auxDate, status, code, description, postings, comment, leadingComments
        /// Present, and true, only for a transaction no journal line can
        /// write, which only CSV data generates (`requireWritable()`).
        case unwritable
        /// Present, and true, only for a transaction whose posting dates are
        /// not the ones its comments write, which only CSV data generates
        /// (`datedAsCSVData`).
        case undatedByComments
    }

    /// Decodes a transaction through `init`, so that a document SwiftLedger
    /// did not write is held to the rules a transaction built in code is held
    /// to, and refused with the same `LedgerError`. A missing
    /// `leadingComments` key is no comments, so that JSON written before the
    /// key existed still decodes.
    ///
    /// One encoded as `unwritable`, an entry generated from CSV data with a
    /// line break or other syntax in a field, is spared the syntax checks,
    /// so that a journal including such data decodes as it encoded.
    /// `LedgerManager` still refuses to write it into a file.
    ///
    /// One encoded as `undatedByComments` keeps the posting dates it encoded
    /// rather than the ones `init` reads from its comments, so that a CSV
    /// posting commented `[2024-02-02=2024-03-03]` still has no secondary
    /// date, as hledger 2.0 reads it in CSV data.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let postings = try container.decode([Posting].self, forKey: .postings)
        try self.init(
            id: container.decode(UUID.self, forKey: .id),
            date: container.decode(JournalDate.self, forKey: .date),
            auxDate: container.decodeIfPresent(JournalDate.self, forKey: .auxDate),
            status: container.decode(ClearingStatus.self, forKey: .status),
            code: container.decodeIfPresent(String.self, forKey: .code),
            description: container.decode(String.self, forKey: .description),
            postings: postings,
            comment: container.decodeIfPresent(String.self, forKey: .comment),
            leadingComments: container.decodeIfPresent([String].self, forKey: .leadingComments) ?? [],
            written: nil,
            checkingSyntax: !(container.decodeIfPresent(Bool.self, forKey: .unwritable) ?? false),
            lots: Self.decoding.lots ?? LotContext(),
            checkingBalance: Self.decoding.lots != nil,
        )
        if try container.decodeIfPresent(Bool.self, forKey: .undatedByComments) == true {
            for (index, posting) in postings.enumerated() {
                (self.postings[index].date, self.postings[index].date2) = (posting.date, posting.date2)
            }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(date, forKey: .date)
        try container.encodeIfPresent(auxDate, forKey: .auxDate)
        try container.encode(status, forKey: .status)
        try container.encodeIfPresent(code, forKey: .code)
        try container.encode(description, forKey: .description)
        try container.encode(asWritten.postings, forKey: .postings)
        try container.encodeIfPresent(comment, forKey: .comment)
        try container.encode(leadingComments, forKey: .leadingComments)
        if (try? requireWritable()) == nil { try container.encode(true, forKey: .unwritable) }
        let written = asWritten.postings
        let redated = written.map { (try? $0.datedByComments(year: date.year)) ?? $0 }
        if zip(written, redated).contains(where: { $0.date != $1.date || $0.date2 != $1.date2 }) {
            try container.encode(true, forKey: .undatedByComments)
        }
    }
}

extension Transaction {
    /// What a transaction being decoded balances by. Alone, it is held to
    /// what its postings say; in a journal, to what the journal's file tree
    /// declares about lots (`LotContext`), which only the whole journal
    /// tells, so `Journal.init(from:)` reads its items once to learn that,
    /// with the balance left unchecked, and again by it.
    enum DecodingBalance {
        case alone
        case unchecked
        case declared(LotContext)

        /// The declarations to balance by, or `nil` to leave the balance
        /// unchecked.
        var lots: LotContext? {
            switch self {
            case .alone: LotContext()
            case .unchecked: nil
            case let .declared(lots): lots
            }
        }
    }

    @TaskLocal static var decoding = DecodingBalance.alone
}
