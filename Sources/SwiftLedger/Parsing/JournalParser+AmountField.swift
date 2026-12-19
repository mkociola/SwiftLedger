// MARK: - Splitting a posting's amount field

import Foundation

extension JournalParser {
    /// The parts a posting's amount field can carry: the amount itself, an
    /// optional price after `@` / `@@`, and an optional balance assertion
    /// after `=`, `==`, `=*` or `==*`.
    ///
    /// Each part is raw source text, trimmed, for `parseAmount` to interpret.
    /// `amount` is empty when the posting elides it and writes only an
    /// assertion, as `Assets:Cash    = $500.00` does.
    struct AmountField {
        var amount: String
        var price: String?
        var priceIsTotal: Bool
        var assertion: String?
        var assertionOperator = BalanceAssertionOperator.single
        /// A cost written after the assertion's amount, `= $1 @ €2`, and
        /// whether it is a total, `@@`.
        var assertionCost: String?
        var assertionCostIsTotal = false
    }

    /// Splits everything written after the account name on a posting line into
    /// its amount, price and balance-assertion parts.
    ///
    /// ledger and hledger write these in one order — `AMOUNT [@|@@ PRICE]
    /// [= ASSERTION]` — so a single left-to-right scan for the first `@` or `=`
    /// finds where the amount stops. A field carrying neither operator comes
    /// back as the amount alone and takes exactly the path it always took;
    /// splitting only ever changes what happens to a line that would otherwise
    /// have had `@ $150.00` swallowed into its commodity name.
    ///
    /// Spacing around the operators is free-form in the source and is not
    /// recorded here: `10 AAPL@$150.00` and `10 AAPL @ $150.00` split alike,
    /// and a posting the serializer has to format is spaced canonically.
    ///
    /// An operator inside double quotes is part of a commodity symbol, as it
    /// is in hledger, so the scan skips a quoted span: `10 "A@B" @ $5.00`
    /// prices ten of `A@B`. Split at the first `@` wherever it stood, the
    /// line was refused over a quote with no partner.
    func splitAmountField(_ field: String) -> AmountField {
        guard let operatorIndex = field.firstIndex(outsideQuotes: { $0 == "@" || $0 == "=" }) else {
            return AmountField(amount: trimmedField(field), price: nil, priceIsTotal: false)
        }
        let amount = trimmedField(field[..<operatorIndex])
        let rest = field[operatorIndex...]
        if rest.first == "=" {
            var field = AmountField(amount: amount, price: nil, priceIsTotal: false)
            field.readAssertion(rest)
            return field
        }

        var price = rest.dropFirst()
        let isTotal = price.first == "@"
        if isTotal { price = price.dropFirst() }
        guard let assertionIndex = price.firstIndex(outsideQuotes: { $0 == "=" }) else {
            return AmountField(amount: amount, price: trimmedField(price), priceIsTotal: isTotal)
        }
        var field = AmountField(amount: amount, price: trimmedField(price[..<assertionIndex]), priceIsTotal: isTotal)
        field.readAssertion(price[assertionIndex...])
        return field
    }
}

extension JournalParser.AmountField {
    /// Reads a balance assertion whose leading `=` is still attached: the
    /// operator, the amount, and a cost after the amount.
    ///
    /// hledger reads the operator as `=`, then an optional second `=`, then
    /// an optional `*`, with nothing between them, so `= *$5` is an `=`
    /// followed by an amount that starts with a star, and is refused as one.
    /// hledger 2.0 also takes a cost after the amount, `= $1 @ €2`: an
    /// assertion ignores it, and an assignment gives it to the amount it
    /// posts.
    mutating func readAssertion(_ text: Substring) {
        var rest = text.dropFirst()
        var written = "="
        if rest.first == "=" { rest = rest.dropFirst(); written += "=" }
        if rest.first == "*" { rest = rest.dropFirst(); written += "*" }
        assertionOperator = BalanceAssertionOperator(rawValue: written) ?? .single
        guard let costStart = rest.firstIndex(outsideQuotes: { $0 == "@" }) else {
            assertion = Self.trimmed(rest)
            return
        }
        assertion = Self.trimmed(rest[..<costStart])
        var cost = rest[rest.index(after: costStart)...]
        assertionCostIsTotal = cost.first == "@"
        if assertionCostIsTotal { cost = cost.dropFirst() }
        assertionCost = Self.trimmed(cost)
    }

    private static func trimmed(_ text: some StringProtocol) -> String {
        String(text).trimmingCharacters(in: .whitespaces)
    }
}

extension JournalParser {
    private func trimmedField(_ text: some StringProtocol) -> String {
        String(text).trimmingCharacters(in: .whitespaces)
    }
}
