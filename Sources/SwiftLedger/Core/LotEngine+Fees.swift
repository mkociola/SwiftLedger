import Foundation

extension LotEngine {
    /// The fees split off the sources of an entry's transfers, each a
    /// posting of its own after the ones the entry writes, by the index of
    /// the source that pays it.
    struct Fees {
        /// How many postings the entry writes, which are the first ones.
        let count: Int
        var payers: [Int] = []

        var indices: Range<Int> {
            count ..< count + payers.count
        }

        /// The posting the entry writes that the one at `index` is read from.
        func written(_ index: Int) -> Int {
            index < count ? index : payers[index - count]
        }

        /// Whether hledger 2.0 comes to the posting at `lhs` before the one
        /// at `rhs`: in the order the entry writes them, a fee just before
        /// what is left of its source.
        func precedes(_ lhs: Int, _ rhs: Int) -> Bool {
            let (left, right) = (written(lhs), written(rhs))
            return left == right && (lhs < count) != (rhs < count) ? rhs < count : (left, lhs) < (right, rhs)
        }

        /// `out`, what each posting was read as, with what the fees were
        /// read as put before what is left of their sources.
        func rejoined(_ out: [[Posting]]) -> [[Posting]] {
            var written = Array(out[..<count])
            for index in indices.reversed() {
                written[self.written(index)].insert(contentsOf: out[index], at: 0)
            }
            return written
        }
    }

    /// Splits the fees taken out of the transfers of `entry` off their
    /// sources (`LotContext.feeSplits(in:countingElided:)`), in `postings`,
    /// the entry's as read so far, and in the entry itself, so that
    /// everything after this reads a fee as the posting it would be had the
    /// file written it.
    /// `priced` holds the postings with their lot costs as prices.
    ///
    /// A fee moves its units at the price of the posting it pays, and shows
    /// them as that posting writes them. What is left of the source shows
    /// them as the assets receiving them do. hledger 2.0 looks for fees
    /// before it fills an elided line, in a journal that tags some commodity
    /// `lots:`, as the balance does (`LotContext.balancing`), and once more
    /// after it, in what is not split yet.
    mutating func splittingFees(
        _ postings: inout [Posting], of entry: inout Transaction, by priced: inout [Posting],
    ) -> Fees {
        var fees = Fees(count: postings.count)
        let unfilled = context.lotCommodities.isEmpty ? [:] : context.feeSplits(in: priced, countingElided: false)
        let splits = unfilled.merging(context.feeSplits(in: priced, countingElided: true)) { first, _ in first }
        for (source, takers) in splits.sorted(by: { $0.key < $1.key }) {
            let commodity = postings[source].amount.commodity
            let received = postings.indices.filter { index in
                index < fees.count && postings[index].amount.quantity > 0
                    && postings[index].amount.commodity == commodity
                    && context.type(of: postings[index])?.base == .asset
            }
            let places = writtenPlaces(of: received, in: entry)
            entry.writtenDigits?[source].amount = places
            for taker in takers {
                let digits = WrittenDigits(amount: entry.writtenDigits?[taker].amount)
                var fee = postings[source].paying(priced[taker])
                // Each side of a transfer shows the fee's price per unit.
                fee.price = fee.price.map { .perUnit($0.cost(of: fee.amount.quantity) / fee.amount.quantity) }
                postings.append(fee)
                priced.append(fee)
                fee.price = nil
                entry.postings.append(fee)
                entry.writtenDigits?.append(digits)
                fees.payers.append(source)
                postings[source].amount -= fee.amount
            }
            (priced[source].amount, entry.postings[source].amount) = (postings[source].amount, postings[source].amount)
        }
        return fees
    }

    /// Reads the postings of `entry` that failed, from `before` on, as the
    /// file writes them, `written`: a source that cannot take what it sends
    /// takes nothing, its fees included, so the lots they took are put back
    /// for the entries after it, and it is reported once.
    mutating func rejoinFees(
        _ moves: inout Moves, into out: inout [[Posting]], of written: Transaction, from before: Int,
    ) {
        let fees = moves.fees
        var failed: Set<Int> = []
        // One refused only for want of a selling price took its lots first.
        let unsold = Set(failures[before...].filter { $0.kind == .noSellingPrice }
            .compactMap(\.postingIndex).map(fees.written))
        let reported = failures[before...].filter { failure in
            guard let index = failure.postingIndex.map(fees.written) else { return true }
            return failed.insert(index).inserted || !fees.payers.contains(index)
        }.map { failure in
            LotFailure(
                transaction: written, postingIndex: failure.postingIndex.map(fees.written), kind: failure.kind,
                message: failure.message,
            )
        }
        failures.replaceSubrange(before..., with: reported)
        for source in Set(fees.payers) where failed.contains(source) && !unsold.contains(source) {
            let holding = Holding(
                account: written.postings[source].accountName, commodity: written.postings[source].amount.commodity,
            )
            for index in [source] + fees.indices.filter({ fees.written($0) == source }) {
                moves.taken[index]?.forEach { hold($0, in: holding) }
                out[index] = index == source ? [written.postings[source]] : []
            }
        }
    }
}
