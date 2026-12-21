// MARK: - Reading one posting line

import Foundation

extension JournalParser {
    struct RawPosting {
        var accountName: String
        /// The name the line wrote, when an `alias` or `apply account` line
        /// books it under another.
        var writtenAccountName: String?
        var kind: Posting.Kind
        var amount: Amount?
        var price: PostingPrice?
        /// The lot the line writes after its amount, or in its account's
        /// name once `booked(by:)` has read it there.
        var costBasis: CostBasis?
        var balanceAssertion: Amount?
        var balanceAssertionOperator = BalanceAssertionOperator.single
        /// The cost written after the assertion's amount, which a balance
        /// assignment gives the amount it posts.
        var assertionCost: PostingPrice?
        /// Whether `amount` is one a balance assignment computed.
        var isAssigned = false
        var status: ClearingStatus?
        var comment: String?
        /// Full-line comments written below this posting, verbatim.
        var trailingComments: [String] = []
        /// The fraction digits the line wrote its amount and its price with.
        var written = WrittenDigits()
        /// The line's 1-based number, for an error about the posting alone.
        var lineNumber: Int
        /// Whether this is the `0` a balance assignment posts when it moves
        /// nothing. hledger 2.0 prints it and leaves it out of what an elided
        /// posting balances, where a `0` the line writes counts as a zero in
        /// no commodity (`remainders(of:)`).
        var movesNothing = false
        /// What the line wrote, when a commodity alias converted it
        /// (`Posting.writtenAmounts`).
        var writtenAmounts: Posting.WrittenAmounts?
        /// A line whose amount or price was calculated (`Posting.expressionLine`).
        var expressionLine: String?
        /// The secondary date the line's comments write, for a leg of a
        /// balance assignment that does not carry the comment
        /// (`assign(_:running:keepingCosts:)`).
        var date2: JournalDate?

        /// This posting booked under the name the `alias` and `apply account`
        /// lines in force give the one it wrote, which it keeps when the two
        /// differ, or refused at its line when hledger 2.0 refuses the
        /// written name (`Transaction.validateAccountNameParts`).
        ///
        /// A name that ends in a lot subaccount, `Assets:Broker:{2026-01-15,
        /// $50}`, is booked under its parent, as hledger 2.0 books it, and
        /// the lot it names is the posting's, unless the amount writes one of
        /// its own. hledger reads the lot from the name the posting is booked
        /// under, after its aliases.
        func booked(by names: AccountNameRewrites) throws -> RawPosting {
            var posting = self
            try posting.book(by: names)
            return posting
        }

        /// Books this posting as `booked(by:)` does, in place, which the
        /// parser does for every posting line and so saves a copy of each.
        mutating func book(by names: AccountNameRewrites) throws {
            let written = accountName
            try Transaction.requireWholeParts(written)
            try names.requireGroups(booking: written)
            accountName = names.booked(written)
            if let lot = Transaction.lotSubaccount(of: accountName) {
                accountName = lot.parent
                costBasis = costBasis?.filled(from: lot.basis) ?? lot.basis
            }
            if accountName != written { writtenAccountName = written }
        }
    }

    /// A price, or the cost a balance assignment writes, read from `raw`
    /// as a total when `isTotal`, with the places it is written at. An
    /// expression has no written places, since its digits are computed.
    private func priced(
        _ raw: String, isTotal: Bool, in style: inout JournalStyleCollector,
    ) throws -> (price: PostingPrice?, places: Int?) {
        let priced = try calculated(raw, in: &style)
        return (isTotal ? .total(priced.amount) : .perUnit(priced.amount), priced.isCalculated ? nil : priced.places)
    }

    func parsePosting(
        _ line: String,
        lineNumber: Int,
        year: Int? = nil,
        into style: inout JournalStyleCollector,
    ) throws -> RawPosting {
        var rest = line.trimmingCharacters(in: .whitespaces)

        // Optional status: a leading `*` or `!`, whatever follows it, as
        // hledger reads it, so `*Expenses` is a cleared posting on `Expenses`.
        let postingStatus = rest.first.flatMap { ClearingStatus(rawValue: String($0)) }
        if postingStatus != nil { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }

        // Account name ends at 2+ spaces, or at end of line. The token is kept
        // as the line writes it for the style observation below; the posting
        // stores the bare name. The comment is split off what follows the
        // name rather than off the whole line, because there the `;` needs no
        // two spaces in front of it, and the field the margin is measured
        // against is the one with the comment already gone.
        let (accountToken, field) = splitAccountAndAmount(rest)
        let (amountStr, comment) = splitPostingComment(field)
        // A tab inside the name is read as a space, as hledger 2.0 reads it.
        let (accountName, kind) = Posting.Kind.split(accountToken.spacing("\t"))
        Self.observeLayout(of: line, account: accountToken, field: amountStr, in: &style)

        // The amount may be trailed by a price and/or a balance assertion,
        // each with an amount of its own (`readAnnotation`).
        var amount: Amount?
        var price: PostingPrice?
        var annotation: WrittenAnnotation?
        var balanceAssertion: Amount?
        var assertionOperator = BalanceAssertionOperator.single
        var assertionCost: PostingPrice?
        var written = WrittenDigits()
        if let rawAmount = amountStr {
            let field: AmountField
            (field, annotation) = try readAnnotation(rawAmount, year: year, lineNumber: lineNumber, in: &style)
            if !field.amount.isEmpty {
                let parsed = try calculated(field.amount, in: &style, posted: true)
                amount = parsed.amount
                (written.amount, written.isCalculated) = (parsed.places, parsed.isCalculated)
            }
            if let rawPrice = field.price {
                (price, written.price) = try priced(rawPrice, isTotal: field.priceIsTotal, in: &style)
            }
            if let rawAssertion = field.assertion {
                (balanceAssertion, written.assertion) = try assertedAmount(rawAssertion, in: &style)
                assertionOperator = field.assertionOperator
            }
            if let rawCost = field.assertionCost {
                (assertionCost, written.assertionCost) = try priced(
                    rawCost, isTotal: field.assertionCostIsTotal, in: &style,
                )
            }
        }

        return RawPosting(
            accountName: accountName,
            kind: kind,
            amount: amount,
            price: price,
            costBasis: annotation.flatMap { lot in amount.map(lot.costBasis(of:)) },
            balanceAssertion: balanceAssertion,
            balanceAssertionOperator: assertionOperator,
            assertionCost: assertionCost,
            status: postingStatus,
            comment: comment?.trimmingCharacters(in: .whitespaces),
            written: written,
            lineNumber: lineNumber,
            expressionLine: written.isCalculated || (price != nil && written.price == nil) ? line : nil,
        )
    }

    /// Shows the style collector how a posting line is laid out: its indent,
    /// and the columns its amount field spans, `field` being the field with
    /// the comment gone.
    private static func observeLayout(
        of line: String, account: String, field: String?, in style: inout JournalStyleCollector,
    ) {
        style.observeIndent(String(line.prefix { $0 == " " || $0 == "\t" }))
        if let field, let start = amountColumn(in: line, after: account) {
            style.observeAmountField(start: start, end: start + field.count)
        }
    }
}
