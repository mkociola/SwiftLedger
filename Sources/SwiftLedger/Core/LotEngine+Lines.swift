import Foundation

extension LotEngine {
    /// One line of an entry as hledger 2.0 holds it: one posting, of every
    /// amount the line was read as, which SwiftLedger keeps as one posting
    /// to an amount (`lines(of:)`).
    private struct Line {
        let legs: ClosedRange<Int>
        let account: String
        let isReal: Bool
        let isAsset: Bool
        let isShort: Bool
        let isEquity: Bool
        /// Whether a `lots: NONE` tag takes the account out of tracking and
        /// no amount of the line names its lot.
        let isOptedOut: Bool
        /// Whether any of its amounts is in a commodity tracked by lots.
        let isLotful: Bool
        let hasBasis: Bool
        let hasPrice: Bool
        let amounts: [Amount]
        /// The amounts a transfer is matched by: the ones naming a lot, or,
        /// where none does, every one.
        let keys: [Amount]

        var isNegative: Bool {
            amounts.contains { $0.quantity < 0 }
        }

        /// Whether `amount` takes units out of lots: a negative one, or a
        /// positive one in a liability, which holds short lots.
        func isOutflow(_ amount: Amount) -> Bool {
            isShort ? amount.quantity > 0 : amount.quantity < 0
        }
    }

    /// The lines of `postings`, one entry's, each as the postings it was
    /// read as, in order. A balance assignment that posts more than one
    /// amount (`JournalSerializer.assignedLine(holding:in:)`) and a line
    /// that wrote no amount and was filled in more than one commodity
    /// (`JournalSerializer.elidedLine(holding:of:)`) were read as several;
    /// every other line as one.
    static func lines(of postings: [Posting]) -> [ClosedRange<Int>] {
        var lines: [ClosedRange<Int>] = []
        var index = postings.startIndex
        while index < postings.endIndex {
            let line = JournalSerializer.assignedLine(holding: index, in: postings)
                ?? JournalSerializer.elidedLine(holding: index, of: postings) ?? index ... index
            lines.append(index ... line.upperBound)
            index = line.upperBound + 1
        }
        return lines
    }

    /// Reads each line of `postings` that holds more than one amount, one
    /// of them `tracked`, naming no lot, in an asset or a liability, as
    /// hledger 2.0 reads the one posting it keeps of them all, in place of
    /// the types `classify(_:in:)` gave its amounts one by one, and returns
    /// the amount each line moves, by the line (`join`). Lines elsewhere,
    /// and a liability's unpriced line beside equity, which hledger 2.0
    /// moves to or from equity, are read amount by amount, as before.
    ///
    /// The line moves out of lots when any of its amounts is negative, and
    /// is lotful when any is, so `= 4 ABC @ $70` posting `-10 ABC` and
    /// `4 ABC @ $70`, and an elided line filled with `$-280` and `10 ABC`,
    /// both dispose. A disposal moves the one amount that takes units out
    /// of lots alone, which may be in a commodity no lot holds, as `$-280`
    /// is, and an acquisition the one that adds them; with several it moves
    /// none, and hledger 2.0 reports it. A transfer of several amounts cannot be grouped by
    /// commodity, which hledger 2.0 reports before it takes any lot.
    ///
    /// The entry's other postings keep the reading `classify(_:in:)` gave
    /// them, which takes the amounts of these lines one by one as their
    /// counterparts, as the corpus has needed so far.
    ///
    /// A line that fails is reported at its first lotful amount and moves
    /// nothing, which holds back that commodity's transfers alone, as any
    /// failing posting does (`process(_:)`). Its transfers are reported
    /// first, sources before destinations, as hledger 2.0 groups them.
    mutating func readLines(
        _ tracked: inout [Int], _ types: inout [Int: LotPostingType], in postings: [Posting], of entry: Transaction,
    ) -> [Int: ClosedRange<Int>] {
        let lines = Self.lines(of: postings).map { line($0, of: postings) }
        let fromEquity = lines.contains { $0.isEquity && !$0.hasBasis }
        let readings = lines.filter { line in
            line.legs.count > 1 && line.isReal && !line.hasBasis && line.legs.contains(where: tracked.contains)
                && (line.isAsset || line.isShort && (line.hasPrice || !fromEquity))
        }.map { ($0, $0.isShort ? shortReading(of: $0, among: lines) : reading(of: $0, among: lines)) }
        var joined: [Int: ClosedRange<Int>] = [:]
        let transfers: [LotPostingType?] = [.transferFrom, .transferTo]
        let ordered = transfers.flatMap { kind in readings.filter { $0.1 == kind } }
            + readings.filter { !transfers.contains($0.1) }
        for (line, kind) in ordered {
            tracked.removeAll(where: line.legs.contains)
            line.legs.forEach { types[$0] = nil }
            let lotful = line.legs.filter { context.lotCommodities.contains(postings[$0].amount.commodity) }
            let at = lotful.first ?? line.legs.lowerBound
            switch kind {
            case nil:
                // Unclassified: its lotful amounts are reported as such.
                tracked += lotful
            case let kind? where transfers.contains(kind):
                fail(.mismatchedTransfer, "This \(kind.rawValue) posting has amounts in several commodities "
                    + "(\(listed(line.legs, of: postings))).", in: entry, at: at)
            case let kind?:
                let moved = line.legs.filter { line.isOutflow(postings[$0].amount) == (kind == .dispose) }
                guard moved.count == 1, let index = moved.first else {
                    fail(.noLotAmount, "\(kind.rawValue) posting has no cost basis", in: entry, at: at)
                    continue
                }
                tracked.append(index)
                types[index] = kind
                joined[index] = line.legs
            }
        }
        tracked.sort()
        return joined
    }

    /// Makes each line of `joined` whose amount moved the one posting
    /// hledger 2.0 keeps of it (`processDisposePosting`,
    /// `processAcquirePosting`): what the amount moved, with the line's
    /// comment and its balance assertion, and the line's other amounts
    /// dropped, so that `= 4 ABC @ $70` that disposes of `-10 ABC` leaves
    /// no `4 ABC` in the account. The assertion was checked before lots
    /// were tracked, against the amounts the file wrote. An amount that
    /// failed to move leaves its line as written. Returns the lines joined.
    ///
    /// An acquisition counts each amount dropped as a lot of the entry's
    /// date with no label, as hledger 2.0 counts every amount of the
    /// posting (`findDatesNeedingLabels`), so that the lot is numbered.
    mutating func join(
        _ joined: [Int: ClosedRange<Int>], into out: inout [[Posting]], types: [Int: LotPostingType],
        of postings: [Posting], in entry: Transaction, failed: ArraySlice<LotFailure>,
    ) -> [Int: ClosedRange<Int>] {
        let joined = joined.filter { moved, _ in !failed.contains { $0.postingIndex == moved } }
        for (moved, line) in joined {
            let (first, last) = (postings[line.lowerBound], postings[line.upperBound])
            for offset in out[moved].indices {
                out[moved][offset].comment = first.comment
            }
            if let end = out[moved].indices.last {
                out[moved][end].trailingComments = postings[line].flatMap(\.trailingComments)
                out[moved][end].balanceAssertion = last.balanceAssertion
                out[moved][end].balanceAssertionOperator = last.balanceAssertionOperator
            }
            for other in line where other != moved {
                out[other] = []
                guard types[moved] == .acquire else { continue }
                unlabelled["\(postings[other].amount.commodity) \(entry.date)", default: 0] += 1
            }
        }
        return joined
    }

    private mutating func line(_ legs: ClosedRange<Int>, of postings: [Posting]) -> Line {
        let first = postings[legs.lowerBound]
        let base = context.type(of: first)?.base
        let hasBasis = postings[legs].contains { $0.costBasis != nil }
        let lotsTag = context.accounts.lotsTag(of: first.accountName)?.tag.value.uppercased()
        return Line(
            legs: legs, account: first.accountName, isReal: first.kind == .real, isAsset: base == .asset,
            isShort: base == .liability, isEquity: base == .equity, isOptedOut: !hasBasis && lotsTag == "NONE",
            isLotful: postings[legs].contains { context.lotCommodities.contains($0.amount.commodity) },
            hasBasis: hasBasis, hasPrice: postings[legs].contains { $0.price != nil },
            amounts: postings[legs].map(\.amount),
            keys: postings[legs].filter { !hasBasis || $0.costBasis != nil }.map(\.amount),
        )
    }

    /// How hledger 2.0 classifies `line`, a posting of several amounts in
    /// an asset account naming no lot, among the entry's `lines`
    /// (`transactionClassifyLotPostings`, `shouldClassifyNegativeLotful`).
    /// Moving out of lots, it is the source of a transfer where another
    /// account receives one of its amounts, or, unpriced, where another
    /// asset receives units of a commodity it sends and no account outside
    /// the assets takes them as a fee; otherwise it is a disposal, unless
    /// such an asset receives them.
    private func reading(of line: Line, among lines: [Line]) -> LotPostingType? {
        let rest = lines.filter { $0.legs != line.legs }
        let tracking = rest.filter { $0.isReal && $0.account != line.account && !$0.isShort && !$0.isOptedOut }
        guard line.isNegative else { return entering(line, rest: rest, tracking: tracking) }
        guard line.isLotful else { return nil }
        let receives = tracking.filter { !$0.isNegative && ($0.hasBasis || $0.isAsset) }
        let isTransfer = line.amounts.contains { amount in receives.contains { Self.matches($0.keys, amount) } }
        let sent = line.amounts.filter { $0.quantity < 0 }
        let sending = Set(sent.map(\.commodity))
        let assetReceives = rest.contains { other in
            other.account != line.account && other.isAsset && !other.isOptedOut && other.isLotful
                && other.amounts.contains { $0.quantity > 0 && sending.contains($0.commodity) }
        }
        let isFee = rest.contains { other in
            !other.isAsset && other.amounts.contains { $0.quantity > 0 && Self.matches(sent, $0) }
        }
        if isTransfer || assetReceives && !isFee && !line.hasPrice { return .transferFrom }
        return line.hasPrice || isFee || !assetReceives ? .dispose : nil
    }

    /// How hledger 2.0 classifies `line`, a posting of several amounts in a
    /// liability, which holds short lots, naming no lot and not moved to or
    /// from equity (`shouldClassifyShort`): lotful, an acquisition where
    /// any amount is negative and it has a price or another commodity pays
    /// for it, and a disposal, covering the short, where none is.
    private func shortReading(of line: Line, among lines: [Line]) -> LotPostingType? {
        guard line.isLotful else { return nil }
        guard line.amounts.contains(where: { $0.quantity < 0 }) else { return .dispose }
        let commodities = Set(line.amounts.map(\.commodity))
        let isPaid = lines.contains { other in
            other.legs != line.legs && other.amounts.contains { !commodities.contains($0.commodity) }
        }
        return line.hasPrice || isPaid ? .acquire : nil
    }

    /// How hledger 2.0 classifies `line` moving into lots
    /// (`shouldClassifyLotful`, `shouldClassifyPositiveLotful`): the
    /// destination of a transfer, unpriced, where another account sends
    /// units of one of its commodities, and otherwise, lotful, an
    /// acquisition where it has a price or another commodity pays for it.
    private func entering(_ line: Line, rest: [Line], tracking: [Line]) -> LotPostingType? {
        let sends = tracking.filter { $0.isNegative && ($0.hasBasis || $0.isLotful && $0.isAsset) }
        let commodities = Set(line.amounts.map(\.commodity))
        if !line.hasPrice, sends.contains(where: { $0.keys.contains { commodities.contains($0.commodity) } }) {
            return .transferTo
        }
        let isPaid = rest.contains { $0.amounts.contains { !commodities.contains($0.commodity) } }
        return line.isLotful && (line.hasPrice || isPaid) ? .acquire : nil
    }

    /// Whether `keys` hold as many units of the commodity of `amount`,
    /// either way.
    private static func matches(_ keys: [Amount], _ amount: Amount) -> Bool {
        keys.contains { $0.commodity == amount.commodity && abs($0.quantity) == abs(amount.quantity) }
    }

    /// The amounts of the postings at `legs` as hledger 2.0 lists the
    /// amounts of one posting: by commodity, each with its price.
    private func listed(_ legs: ClosedRange<Int>, of postings: [Posting]) -> String {
        let ordered = legs.sorted { lhs, rhs in
            let (left, right) = (postings[lhs].amount.commodity, postings[rhs].amount.commodity)
            return left == right ? lhs < rhs : left.unicodeScalars.lexicographicallyPrecedes(right.unicodeScalars)
        }
        return ordered.map { index in
            let posting = postings[index]
            let price = posting.price.map { price in
                if case .total = price { " @@ " + shown(price.amount) } else { " @ " + shown(price.amount) }
            }
            return shown(posting.amount) + (price ?? "")
        }.joined(separator: ", ")
    }
}
