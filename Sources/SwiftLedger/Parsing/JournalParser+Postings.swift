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
        var status: ClearingStatus?
        var comment: String?
        /// Full-line comments written below this posting, verbatim.
        var trailingComments: [String] = []
        /// The fraction digits the line wrote its amount and its price with.
        var written = WrittenDigits()
        /// The line's 1-based number, for an error about the posting alone.
        var lineNumber: Int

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
            try Transaction.requireWholeParts(accountName)
            var posting = self
            posting.accountName = names.booked(accountName)
            if let lot = Transaction.lotSubaccount(of: posting.accountName) {
                posting.accountName = lot.parent
                posting.costBasis = costBasis ?? lot.basis
            }
            if posting.accountName != accountName { posting.writtenAccountName = accountName }
            return posting
        }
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
        let (accountName, kind) = Posting.Kind.split(accountToken.replacingOccurrences(of: "\t", with: " "))
        Self.observeLayout(of: line, account: accountToken, field: amountStr, in: &style)

        // The amount may be trailed by a price and/or a balance assertion.
        // An empty part is dropped rather than parsed: a dangling `@` is not
        // an amount, and refusing to load the file over one would be the very
        // failure this splitting exists to remove.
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
                let parsed = try observed(field.amount, lineNumber: lineNumber, in: &style, posted: true)
                amount = parsed.amount
                written.amount = parsed.shape.fractionDigits
            }
            if let rawPrice = field.price, !rawPrice.isEmpty {
                let priced = try observed(rawPrice, lineNumber: lineNumber, in: &style)
                price = field.priceIsTotal ? .total(priced.amount) : .perUnit(priced.amount)
                written.price = priced.shape.fractionDigits
            }
            if let rawAssertion = field.assertion, !rawAssertion.isEmpty {
                balanceAssertion = try observed(rawAssertion, lineNumber: lineNumber, in: &style).amount
                assertionOperator = field.assertionOperator
            }
            if let rawCost = field.assertionCost {
                let cost = try observed(rawCost, lineNumber: lineNumber, in: &style).amount
                assertionCost = field.assertionCostIsTotal ? .total(cost) : .perUnit(cost)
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

    /// One amount of a posting line read, and shown to the style collector
    /// as the file wrote it.
    private func observed(
        _ raw: String, lineNumber: Int, in style: inout JournalStyleCollector, posted: Bool = false,
    ) throws -> ShapedAmount {
        let parsed = try parseShapedAmount(raw, lineNumber: lineNumber, in: style)
        style.observe(raw, shape: parsed.shape, as: parsed.amount, posted: posted)
        return parsed
    }
}
