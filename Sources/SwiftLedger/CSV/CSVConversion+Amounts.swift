// MARK: - Amounts in CSV data

import Foundation

/// An amount a CSV rule gives a posting, with its cost and the digits it was
/// written with, for balancing as a journal balances.
struct CSVPostedAmount {
    var amount: Amount
    var price: PostingPrice?
    var written: WrittenDigits
    /// The lot written after the amount, `{$50}`, as in a journal.
    var annotation: JournalParser.WrittenAnnotation?

    /// What the unnumbered `amount` fields give the second posting: the
    /// first's amount negated, and converted to its cost when it has one,
    /// in the first's lot when it has none, as hledger 2.0 writes it.
    var negatedAtCost: CSVPostedAmount {
        let cost = price?.cost(of: amount.quantity) ?? amount
        let negated = Amount(
            quantity: -cost.quantity, commodity: cost.commodity, commodityIsPrefix: cost.commodityIsPrefix,
        )
        var digits = WrittenDigits(amount: price == nil ? written.amount : nil)
        digits.isCalculated = price == nil && written.isCalculated
        return CSVPostedAmount(
            amount: negated, price: nil, written: digits, annotation: price == nil ? annotation : nil,
        )
    }
}

extension CSVConversion {
    /// The amount text posting `number` takes, and whether it came from the
    /// unnumbered fields, which set the first two postings.
    ///
    /// The numbered fields, `amountN`, `amountN-in` and `amountN-out`, come
    /// first; the unnumbered ones count only when none of those is set. An
    /// `-out` value is negated. When more than one value is set, the one that
    /// is not zero is taken, or the first when all are zero, and two that are
    /// not zero refuse the record, as hledger refuses it.
    func amount(of number: Int, _ values: CSVFieldValues) throws -> (text: String, unnumbered: Bool)? {
        let numbered = try candidates(["amount\(number)", "amount\(number)-in", "amount\(number)-out"], values)
        if !numbered.isEmpty { return try (pick(numbered, posting: number), false) }
        guard number <= 2 else { return nil }
        let unnumbered = try candidates(["amount", "amount-in", "amount-out"], values)
        return try unnumbered.isEmpty ? nil : (pick(unnumbered, posting: number), true)
    }

    /// The values of `fields` that are not empty once their signs are
    /// simplified (`CSVSign`), the last of them negated.
    private func candidates(_ fields: [String], _ values: CSVFieldValues) throws -> [String] {
        try fields.enumerated().compactMap { index, field in
            guard let value = try values.value(field) else { return nil }
            guard CSVSign.reads(value.trimmingCharacters(in: .whitespaces)) else {
                throw LedgerError.invalidAmount(value)
            }
            let simplified = CSVSign(value).simplified
            let text = index == 2 && !simplified.isEmpty ? Self.negated(simplified) : simplified
            return text.isEmpty ? nil : text
        }
    }

    /// `text`, an `-out` value, negated. An amount expression is negated
    /// whole, as hledger 2.0 negates it: `2+3` is -5, not `-2+3`.
    private static func negated(_ text: String) -> String {
        let amount = text.prefix { !"@{=;".contains($0) }
        guard CSVSign.holdsOperator(amount) else { return CSVSign("-" + text).simplified }
        return "-(" + amount.trimmingCharacters(in: .whitespaces) + ") " + text[amount.endIndex...]
    }

    private func pick(_ texts: [String], posting number: Int) throws -> String {
        guard texts.count > 1 else { return texts[0] }
        // An expression's result counts as zero when it rounds to zero at the
        // places it was written with, as hledger 2.0 shows it: `1/3` is 0.
        let nonZero = try texts.filter { text in
            let posted = try parsed(text, currency: nil)
            let places = posted.written.isCalculated ? posted.written.amount : nil
            return places.map { JournalParser.rounded(posted.amount.quantity, scale: $0) != 0 }
                ?? !posted.amount.isZero
        }
        guard nonZero.count <= 1 else {
            throw LedgerError.parseError(
                line: 0,
                message: "Multiple non-zero amounts were assigned for an amount field, for posting \(number). "
                    + "Please ensure just one non-zero amount is assigned, perhaps with an if rule.",
            )
        }
        return nonZero.first ?? texts[0]
    }

    /// `text` read as a posting's amount, with a lot and a cost after `@`
    /// or `@@`, through the parser's own amount functions, and given
    /// `currency` when it names no commodity of its own. The amount and the
    /// cost may each be an amount expression, as in a journal
    /// (`JournalParser.calculatedAmount`), unless the text is a balance,
    /// which hledger 2.0 reads as an amount alone.
    func parsed(_ text: String, currency: String?, isBalance: Bool = false) throws -> CSVPostedAmount {
        guard CSVSign.reads(text.trimmingCharacters(in: .whitespaces)) else {
            throw LedgerError.invalidAmount(text)
        }
        let style = readingStyle(currency)
        var lotStyle = style
        let (field, annotation) = try parser.readAnnotation(
            CSVSign(text).simplified, year: nil, lineNumber: 0, in: &lotStyle,
        )
        // A balance assertion is a journal's, which hledger 2.0 never reads
        // in an amount field.
        guard field.assertion == nil else { throw LedgerError.invalidAmount(text) }
        let calculated = try isBalance
            ? JournalParser.CalculatedAmount(
                plain: parser.parseShapedAmount(field.amount, lineNumber: 0, in: style), raw: field.amount,
            )
            : parser.calculatedAmount(field.amount, in: style)
        var posted = try CSVPostedAmount(
            amount: withCurrency(calculated.amount, currency),
            written: WrittenDigits(amount: calculated.places, isCalculated: calculated.isCalculated),
            annotation: annotation,
        )
        if let rawPrice = field.price, !rawPrice.isEmpty {
            let price = try parser.calculatedAmount(rawPrice, in: style)
            posted.price = field.priceIsTotal ? .total(price.amount) : .perUnit(price.amount)
            posted.written.price = price.isCalculated ? nil : price.places
        }
        return posted
    }

    /// The style a record's amounts are read in: the rules' `decimal-mark`,
    /// or failing that the decimal mark of the `currency` rule's sample
    /// amount, which hledger 2.0 reads every amount of the record by, in any
    /// commodity: under `currency 1.000,00 EUR`, `1.500` is fifteen hundred.
    private func readingStyle(_ currency: String?) -> JournalStyleCollector {
        guard rules.decimalMark == nil, let currency,
              let sample = try? parser.parseShapedAmount(currency, lineNumber: 0, isSample: true),
              let mark = JournalStyleCollector.decimalMark(of: sample.shape) else { return style }
        var style = style
        style.declareDecimalMark(mark)
        return style
    }

    /// `amount` in the `currency` rule's commodity when it names none. The
    /// rule gives a symbol, written in front of the number with no space, or
    /// a sample amount showing where the symbol goes (`currencySymbol`).
    ///
    /// - Throws: `LedgerError.parseError` for a value that is neither, a
    ///   number or a bare symbol holding a space say, which hledger 2.0
    ///   refuses as a currency.
    private func withCurrency(_ amount: Amount, _ currency: String?) throws -> Amount {
        guard amount.commodity.isEmpty, let currency else { return amount }
        if let sample = try? parser.parseShapedAmount(currency, lineNumber: 0).amount, !sample.commodity.isEmpty {
            return Amount(
                quantity: amount.quantity, commodity: sample.commodity, commodityIsPrefix: sample.commodityIsPrefix,
            )
        }
        guard let symbol = Self.currencySymbol(currency) else {
            throw LedgerError.parseError(line: 0, message: "could not parse \"\(currency)\" as a currency")
        }
        return Amount(quantity: amount.quantity, commodity: symbol, commodityIsPrefix: true)
    }

    /// The symbol a `currency` value with no number in it names, as hledger
    /// 2.0 reads one: a bare symbol, `kr`, one in double quotes, `"Mutual
    /// Fund"`, whose quotes are no part of it, or a bare symbol followed by
    /// a lone decimal point, which hledger reads as a number with no digits,
    /// so `Rs.` names `Rs`.
    private static func currencySymbol(_ currency: String) -> String? {
        if let quoted = try? JournalParser.quotedSymbol(opening: currency[...], raw: currency) {
            return quoted.rest.isEmpty && !quoted.symbol.isEmpty ? quoted.symbol : nil
        }
        let symbol = currency.hasSuffix(".") ? String(currency.dropLast()) : currency
        guard !symbol.isEmpty, JournalParser.isBareSymbol(symbol), !symbol.contains(";") else { return nil }
        return symbol
    }
}
