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
        /// Whether this is the `0` a balance assignment posts when it moves
        /// nothing. hledger 2.0 prints it and leaves it out of what an elided
        /// posting balances, where a `0` the line writes counts as a zero in
        /// no commodity (`remainders(of:)`).
        var movesNothing = false
        /// What the line wrote, when a commodity alias converted it
        /// (`Posting.writtenAmounts`).
        var writtenAmounts: Posting.WrittenAmounts?
        /// The secondary date the line's comments write, for a leg of a
        /// balance assignment that does not carry the comment
        /// (`assign(_:running:keepingCosts:)`).
        var date2: JournalDate?

        /// This posting booked under the name the `alias` and `apply account`
        /// lines in force give the one it wrote, which it keeps when the two
        /// differ, or refused at its line when hledger 2.0 refuses either
        /// name (`Transaction.validateAccountNameParts`).
        func booked(by names: AccountNameRewrites) throws -> RawPosting {
            try Transaction.requireWholeParts(accountName)
            try names.requireGroups(booking: accountName)
            var posting = self
            posting.accountName = names.booked(accountName)
            try Transaction.requireLotNameIfBraced(posting.accountName)
            if posting.accountName != accountName { posting.writtenAccountName = accountName }
            return posting
        }
    }

    func parsePosting(
        _ line: String,
        lineNumber: Int,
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
        style.observeIndent(String(line.prefix { $0 == " " || $0 == "\t" }))
        if let amountStr, let start = Self.amountColumn(in: line, after: accountToken) {
            style.observeAmountField(start: start, end: start + amountStr.count)
        }

        // The amount may be trailed by a price and/or a balance assertion.
        // An empty part is dropped rather than parsed: a dangling `@` is not
        // an amount, and refusing to load the file over one would be the very
        // failure this splitting exists to remove.
        var amount: Amount?
        var price: PostingPrice?
        var balanceAssertion: Amount?
        var assertionOperator = BalanceAssertionOperator.single
        var assertionCost: PostingPrice?
        var written = WrittenDigits()
        if let rawAmount = amountStr {
            let field = splitAmountField(rawAmount)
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
            balanceAssertion: balanceAssertion,
            balanceAssertionOperator: assertionOperator,
            assertionCost: assertionCost,
            status: postingStatus,
            comment: comment?.trimmingCharacters(in: .whitespaces),
            written: written,
            lineNumber: lineNumber,
        )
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
