// MARK: - Resolving elided posting amounts

import Foundation

extension JournalParser {
    /// Fills in the amount of the postings that elided one.
    ///
    /// Elision is resolved per balancing group, the way hledger infers one: at
    /// most one real posting may elide its amount and it takes what the other
    /// real postings leave over, and likewise at most one bracketed posting
    /// among the bracketed ones. The two groups never see each other, so an
    /// elided cash leg is not quietly paid for by an envelope.
    ///
    /// What the elided posting leaves over is a remainder per commodity, not a
    /// single amount: the standard opening-balances entry writes a dollar leg
    /// and a pound leg and lets one `equity:opening balances` line absorb both.
    /// Since `Posting` carries one amount, such a line expands here into one
    /// posting per commodity with something left to absorb (or a zero in each
    /// commodity when none has, see `remainders(of:)`), sorted by
    /// commodity symbol, sitting where the elided line was. That is what
    /// ledger and hledger infer, and it is the order hledger prints the entry
    /// back in.
    ///
    /// A parenthesised posting takes part in no balance, so there is nothing to
    /// infer its amount from and any number of them may elide one: each reads
    /// as zero in no commodity, exactly as if the user had written `0`, which
    /// is also how an elision with nothing to balance against is read here.
    /// hledger is the tool followed on this point; ledger-cli would hand a lone
    /// null-amount posting the real remainder instead.
    ///
    /// A transaction with no postings has nothing to resolve and comes back
    /// empty.
    ///
    /// In an entry where a lot posting takes from a lot, the postings to Gain
    /// accounts take no part in the balance (`LotContext`), so they neither
    /// pay for an elided amount nor count as one: a Gain posting that elides
    /// its amount is left as `Posting.isElidedGain`, since what it holds is
    /// the gain the disposal realises, and the cash leg may elide its own
    /// beside it, as hledger 2.0 allows.
    ///
    /// Returns, beside the postings and index for index with them, the digits
    /// each one's numbers were written with. `year` is the entry's, for the
    /// short dates a split elided line's comments write.
    func resolveElisions(
        _ rawPostings: [RawPosting], year: Int, lots: LotContext = LotContext(),
    ) throws -> (postings: [Posting], written: [WrittenDigits]) {
        let amounts = rawPostings.map { raw in raw.amount.map { Self.posting(from: raw, amount: $0) } }
        let (gains, priced) = try gainsAndPriced(rawPostings, amounts: amounts, lots: lots)
        var fills: [Posting.Kind: [Amount]] = [:]
        // Each posting's index among the postings that write an amount,
        // which `priced` holds, counted once for the whole entry.
        var count = 0
        let ordinals = amounts.map { amount in
            defer { count += amount == nil ? 0 : 1 }
            return count
        }
        for kind in [Posting.Kind.real, .balancedVirtual] {
            let group = rawPostings.indices.filter { rawPostings[$0].kind == kind && !gains[$0] }
            let elided = group.count(where: { amounts[$0] == nil })
            guard elided <= 1 else { throw LedgerError.multipleElidedPostings }
            if elided == 1 {
                // The `0` an assignment posts when it moves nothing is left out.
                let counted = group.filter { amounts[$0] != nil && !rawPostings[$0].movesNothing }
                // The fees split off transfers, all real, come after them.
                let fees = kind == .real ? priced[amounts.count(where: { $0 != nil })...] : []
                fills[kind] = remainders(of: counted.map { priced[ordinals[$0]] } + fees)
            }
        }

        // An amount the parser inferred was written by nobody, so it brings
        // no digits of its own and is measured at the digits it needs. The
        // two lists are filled side by side, rather than split off a list
        // of pairs, so that no posting is copied more than once on its way.
        var postings: [Posting] = []
        var digits: [WrittenDigits] = []
        postings.reserveCapacity(rawPostings.count)
        digits.reserveCapacity(rawPostings.count)
        for index in rawPostings.indices {
            if let posting = amounts[index] {
                postings.append(posting)
                digits.append(rawPostings[index].written)
                continue
            }
            let raw = rawPostings[index]
            if raw.kind == .virtual || gains[index] {
                var posting = Self.posting(from: raw, amount: Self.zero)
                posting.isElidedGain = gains[index]
                postings.append(posting)
                digits.append(WrittenDigits())
                continue
            }
            guard let fill = fills[raw.kind], !fill.isEmpty else {
                throw LedgerError.cannotResolveElision
            }
            // A lot subaccount's name gives no lot to an amount it did not
            // write, as hledger 2.0 reads it: the remainder is a transfer.
            var unlotted = raw
            unlotted.costBasis = nil
            // Each is marked as the line that elided its amount
            // (`Posting.isElided`), for the lot engine and for a rebuilt
            // entry, which leaves the amount out again.
            for var leg in try Self.postings(from: unlotted, amounts: fill, year: year) {
                leg.isElided = true
                postings.append(leg)
                digits.append(WrittenDigits())
            }
        }
        return (postings, digits)
    }

    /// What the one posting of a group that elided its amount takes: minus the
    /// sum of what the rest of its own group wrote, one amount per commodity
    /// that does not already net to zero, sorted by symbol. The sort compares
    /// Unicode code points, as hledger does, rather than following a locale,
    /// so `EUR` comes before `eur` and both before `£` and `€`; the order the
    /// entry wrote them in plays no part. A
    /// priced posting contributes what it cost, not what it moved, so that a
    /// share purchase can balance an elided cash leg. A group in which nobody
    /// wrote an amount leaves zero to absorb, in no commodity (`zero`).
    ///
    /// The caller leaves out the `0` an assignment posts when it moves
    /// nothing, as hledger 2.0 balances without it.
    ///
    /// A group whose written amounts already balance in every commodity leaves
    /// a zero in each of them rather than nothing, still sorted by symbol, so
    /// that the line the user wrote is still a posting and a rebuilt entry
    /// writes the `$0` and `0 EUR` lines `hledger print -x` writes. Only when
    /// some commodity leaves something over are the ones that net out
    /// dropped, which hledger does too.
    func remainders(of group: [Posting]) -> [Amount] {
        let written = group.map(\.atCost)
        guard !written.isEmpty else { return [Self.zero] }

        var sums: [String: (quantity: Decimal, isPrefix: Bool)] = [:]
        for amount in written {
            sums[amount.commodity, default: (.zero, amount.commodityIsPrefix)].quantity += amount.quantity
        }

        let remainders = sums
            .sorted { $0.key.unicodeScalars.lexicographicallyPrecedes($1.key.unicodeScalars) }
            .map { Amount(quantity: -$0.value.quantity, commodity: $0.key, commodityIsPrefix: $0.value.isPrefix) }
        let leftOver = remainders.filter { $0.quantity != .zero }
        return leftOver.isEmpty ? remainders : leftOver
    }

    /// Which of `rawPostings` are Gain postings the balance leaves out, index
    /// for index with them, and the postings that write an amount as the
    /// balance prices them (`LotContext.balancing`), in their order, the fees
    /// it splits off after them.
    /// `amounts` holds, index for index, the posting each raw one reads as
    /// when it writes an amount.
    ///
    /// An entry holding no lot has no gain to leave out, and `balancing`
    /// would only drop its redundant costs (`LotContext.holdsNoLot(_:)`), so
    /// such an entry asks for no more than that. The elided lines count only
    /// once a lot is held, and a lot an elided line's name writes is taken
    /// off it by `resolveElisions(_:year:lots:)`.
    private func gainsAndPriced(
        _ rawPostings: [RawPosting], amounts: [Posting?], lots: LotContext,
    ) throws -> (gains: [Bool], priced: [Posting]) {
        var lots = lots
        let written = amounts.compactMap(\.self)
        guard !lots.holdsNoLot(written) else {
            let noGains = [Bool](repeating: false, count: rawPostings.count)
            return (noGains, lots.withoutRedundantCosts(written, places: nil))
        }
        // A sale whose price conversion postings record is no disposal here:
        // hledger 2.0 fills an elided gain beside it as it fills any line,
        // and checks it as a gain only then. It pairs conversion postings
        // written next to each other, so the elided lines count as lines.
        let lines = rawPostings.indices.map { amounts[$0] ?? Self.posting(from: rawPostings[$0], amount: Self.zero) }
        let sold = zip(lots.withoutRedundantCosts(lines, places: nil), amounts).filter { $1 != nil }.map(\.0)
        let gainAccounts = lots.gains(rawPostings.map(\.accountName), among: sold)
        let gains = rawPostings.indices.map { rawPostings[$0].kind == .real && gainAccounts[$0] }
        // hledger 2.0 infers one gain at most, the disposal's.
        guard gains.indices.count(where: { gains[$0] && amounts[$0] == nil }) <= 1 else {
            throw LedgerError.multipleElidedPostings
        }
        let elided = rawPostings.indices.filter { rawPostings[$0].amount == nil && !gains[$0] }
        return (gains, lots.balancing(
            written, elided: elided.map { rawPostings[$0].accountName },
            fillsReal: elided.contains { rawPostings[$0].kind == .real },
        ))
    }

    /// What an elided amount with nothing to balance against reads as: zero
    /// in no commodity, the amount a written `0` is where no `D` line stands
    /// above it. hledger reads it so whatever the entry's other amounts are
    /// written in and whatever a `D` line names, since a `D` line reaches a
    /// number the file wrote and this one it did not (issue #148). A rebuilt
    /// entry writes it `0`, as `hledger print -x` does.
    static let zero = Amount(quantity: .zero, commodity: "")

    static func posting(from raw: RawPosting, amount: Amount) -> Posting {
        var posting = Posting(
            accountName: raw.accountName,
            kind: raw.kind,
            amount: amount,
            price: raw.price,
            balanceAssertion: raw.balanceAssertion,
            balanceAssertionOperator: raw.balanceAssertionOperator,
            status: raw.status,
            comment: raw.comment,
            trailingComments: raw.trailingComments,
            costBasis: raw.costBasis,
        )
        posting.writtenAccountName = raw.writtenAccountName
        // An amount the posting was given in place of the written one, a
        // leg of an assignment say, is not the one the line wrote.
        posting.writtenAmounts = amount == raw.amount ? raw.writtenAmounts : nil
        posting.expressionLine = amount == raw.amount ? raw.expressionLine : nil
        (posting.date2, posting.isAssigned) = (raw.date2, raw.isAssigned)
        // A price an expression came to wrote no places of its own, and is
        // written back with every digit it holds.
        posting.priceDigits = raw.price.map { raw.written.price ?? LotEngine.places(of: $0.amount.quantity) }
        return posting
    }

    /// One posting per amount, sharing the account, kind and status the elided
    /// line wrote, with the fields that belong to the line rather than to an
    /// amount handed to one of them.
    ///
    /// Which one is a question of where the reader would look for it. The
    /// inline comment sat at the end of the first line and the full-line
    /// comments sat under the last, so they go there. A price on a line that
    /// wrote no amount prices nothing, and stays on the first posting, which
    /// is where it was before an elision could expand. The dates the line's
    /// comments write are the line's, as hledger reads them, so every posting
    /// gets them, wherever the comment went. A balance assertion never gets
    /// here: a line with one and no amount is a balance assignment, given its
    /// amounts by `finish(_:)` before the elision is resolved.
    static func postings(from raw: RawPosting, amounts: [Amount], year: Int) throws -> [Posting] {
        guard amounts.count > 1 else { return amounts.map { posting(from: raw, amount: $0) } }
        let line = try posting(from: raw, amount: amounts[0]).datedByComments(year: year)
        return amounts.enumerated().map { index, amount in
            var leg = Posting(
                accountName: raw.accountName,
                kind: raw.kind,
                amount: amount,
                price: index == 0 ? raw.price : nil,
                balanceAssertion: nil,
                status: raw.status,
                comment: index == 0 ? raw.comment : nil,
                trailingComments: index == amounts.count - 1 ? raw.trailingComments : [],
            )
            (leg.date, leg.date2) = (line.date, line.date2)
            leg.writtenAccountName = raw.writtenAccountName
            return leg
        }
    }
}
