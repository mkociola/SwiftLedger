import Foundation

/// How hledger 2.0's lot tracking reads a lot posting, as `hledger print -a`
/// tags it `ptype:`. The raw values are hledger's.
public enum LotPostingType: String, Sendable, Codable, Hashable {
    /// Adds units to a new lot: a purchase, or a short sale in a liability.
    case acquire
    /// Takes units from lots, for a price that realises a gain, or in kind.
    case dispose
    /// Takes units from lots that another posting of the entry receives.
    case transferFrom = "transfer-from"
    /// Receives the lots a transfer-from posting takes.
    case transferTo = "transfer-to"
    /// Records the gain the entry's disposals realise.
    case gain
}

/// What hledger 2.0's lot tracking made of a posting, beside what its file
/// writes.
struct LotReading: Hashable {
    var type: LotPostingType?
    var isGenerated = false
    var isSplit = false
    /// Whether the lot the posting adds units to or takes them from is in
    /// an AVERAGE pool, which `hledger balance --lots` names without the
    /// cost every lot of the pool shares.
    var isPooled = false
    /// The posting of the file this one was derived from, `nil` for a gain
    /// posting `Ledger` made up.
    var origin: LotOrigin?
}

/// The posting an entry's file writes that `Ledger` derived postings from:
/// the posting, where it stands in its entry, and how many postings it was
/// read as. An editor rebuilds an entry from the postings `Ledger` hands
/// it, and `Transaction.init` puts each back as its file wrote it
/// (`Transaction.written(_:)`), so that a renamed sale is not written with
/// the lots, prices and gains hledger infers from it. A class, since a
/// posting cannot hold a posting.
final class LotOrigin: Hashable, Sendable {
    let posting: Posting
    let index: Int
    let count: Int
    /// The other postings of its line, before and after it, where the lot
    /// engine kept this one alone of a line of several (`LotEngine.join`):
    /// they are written back beside it.
    let before: [Posting]
    let after: [Posting]

    init(posting: Posting, index: Int, count: Int, before: [Posting] = [], after: [Posting] = []) {
        (self.posting, self.index, self.count) = (posting, index, count)
        (self.before, self.after) = (before, after)
    }

    static func == (lhs: LotOrigin, rhs: LotOrigin) -> Bool {
        lhs.index == rhs.index && lhs.count == rhs.count && lhs.posting == rhs.posting
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(index)
        hasher.combine(posting)
    }
}

public extension Posting {
    /// How hledger 2.0's lot tracking read the posting, or `nil` for one it
    /// did not read as a lot posting or a gain.
    ///
    /// Only the entries `Ledger` derives from its journal carry this, as
    /// they carry every other fact the lot engine inferred: the lot a
    /// disposal took from in `costBasis`, a price worked out from the other
    /// postings in `price`, the amount of a gain posting written without
    /// one. A journal's own entries hold what their file writes, which is
    /// what a rebuilt entry writes back.
    var lotType: LotPostingType? {
        lotReading?.type
    }

    /// Whether `Ledger` made this posting up: a gain posting for an entry
    /// that disposes of a lot and writes none, as hledger 2.0 adds one and
    /// tags it `generated-posting:`. A journal holds none, and no file is
    /// ever written one.
    var isGenerated: Bool {
        lotReading?.isGenerated ?? false
    }

    /// Whether this posting is one part of a posting the file writes once
    /// that took from several lots, split per lot as hledger 2.0 splits it
    /// and tags it `lotsplit-posting:`.
    var isLotSplit: Bool {
        lotReading?.isSplit ?? false
    }
}
