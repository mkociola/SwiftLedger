// MARK: - Amount expressions

import Foundation

extension JournalParser {
    /// A posting's amount or cost, read as an amount or, when it is none, as
    /// an amount expression, hledger 2.0's inline arithmetic: `$50.20 +
    /// $16.54`, `$800.00 * 0.05`, `($92.00 + $15.00) / 3`.
    struct CalculatedAmount {
        var amount: Amount
        /// The decimal places it counts toward its entry's places in
        /// `amount.commodity`, the places a posting rounds a calculated
        /// amount to and balances at (`roundingCalculated(_:)`).
        var places: Int
        /// Whether it was an expression. A posting's amount is then still to
        /// be rounded to its entry's places, and a cost never is.
        var isCalculated: Bool
        /// The amounts it was written with, for the style collector: the
        /// amount itself, or each of an expression's that names a commodity.
        var written: [(raw: String, shaped: ShapedAmount)]

        /// `raw` read as an amount alone.
        init(plain: ShapedAmount, raw: String, places: Int? = nil) {
            amount = plain.amount
            self.places = places ?? plain.shape.fractionDigits
            isCalculated = false
            written = [(raw, plain)]
        }

        init(amount: Amount, places: Int, written: [(raw: String, shaped: ShapedAmount)]) {
            self.amount = amount
            self.places = places
            isCalculated = true
            self.written = written
        }
    }

    /// `raw` read as hledger 2.0 reads a posting's amount or cost.
    ///
    /// An amount is read first, exactly as it always was, and only text no
    /// amount can be is read as an expression. The two grammars share no
    /// text, so the order decides nothing but which refusal a line that is
    /// neither gets: the amount's own, unless the text holds an operator or
    /// a parenthesis the expression reader got past. An amount refused for a
    /// reason with a name (`LedgerError.unreadableAmount`) keeps it unless
    /// the reader worked out an operation or closed a parenthesis before it
    /// stopped: `(A) 10` is refused for opening its symbol with `(`, and
    /// `($1 + $2` for leaving the parenthesis open.
    ///
    /// A bare number below a `D` line counts that line's decimal places as
    /// well as its own, as hledger 2.0 styles it, which is why `posted` is
    /// asked: only a posting's own amount counts toward its entry's places.
    func calculatedAmount(
        _ raw: String, in style: JournalStyleCollector, posted: Bool = false,
    ) throws -> CalculatedAmount {
        let plain: ShapedAmount
        do {
            plain = try parseShapedAmount(raw, lineNumber: 0, in: style)
        } catch let refusal as LedgerError {
            var reader = ExpressionReader(raw: raw, parser: self, style: style)
            do {
                return try reader.read()
            } catch {
                if case .unreadableAmount = refusal, !reader.hasCombined, !reader.isTooDeep { throw refusal }
                throw reader.isExpression ? error : refusal
            }
        }
        var places = plain.shape.fractionDigits
        if posted, style.defaultCommodity != nil, Self.writesNoSymbol(raw) {
            places = max(places, style.defaultCommodityPlaces)
        }
        return CalculatedAmount(plain: plain, raw: raw, places: places)
    }

    /// `calculatedAmount(_:in:posted:)`, with every amount it was written
    /// with shown to the style collector.
    func calculated(
        _ raw: String, in style: inout JournalStyleCollector, posted: Bool = false,
    ) throws -> CalculatedAmount {
        let calculated = try calculatedAmount(raw, in: style, posted: posted)
        for (text, shaped) in calculated.written {
            style.observe(text, shape: shaped.shape, as: shaped.amount, posted: posted)
        }
        return calculated
    }

    /// A balance assertion's or assignment's amount, which hledger 2.0 reads
    /// as an amount and never as an expression: `= $5 + $5` is refused, and
    /// named for what it is rather than as a typo. Comes back with the
    /// decimal places it was written with.
    func assertedAmount(_ raw: String, in style: inout JournalStyleCollector) throws -> (Amount, Int) {
        do {
            let parsed = try parseShapedAmount(raw, lineNumber: 0, in: style)
            style.observe(raw, shape: parsed.shape, as: parsed.amount, posted: false)
            return (parsed.amount, parsed.shape.fractionDigits)
        } catch let LedgerError.invalidAmount(text) {
            guard (try? calculatedAmount(raw, in: style))?.isCalculated == true else {
                throw LedgerError.invalidAmount(text)
            }
            throw LedgerError.unreadableAmount(text, reason: "a balance assertion or assignment takes an amount, "
                + "not an amount expression")
        }
    }

    /// `postings` with each amount an expression calculated rounded to its
    /// entry's places, as hledger 2.0 rounds it: half to even, to the most
    /// decimal places the entry writes that commodity's amounts with,
    /// counting the amounts inside expressions and balance assignments, but
    /// not costs, assertions, or the plain numbers an amount is multiplied
    /// or divided by. So `$100 / 3` is `$33.33` beside `$-100.00`, and `$33`
    /// when every dollar amount is whole. The posting then balances at those
    /// places, which are the ones hledger checks the entry at.
    ///
    /// Places are counted by the symbol the file wrote, before a commodity
    /// alias converts it, as hledger 2.0 counts them.
    static func roundingCalculated(_ postings: [RawPosting]) -> [RawPosting] {
        guard postings.contains(where: \.written.isCalculated) else { return postings }
        var places: [String: Int] = [:]
        for raw in postings {
            let counted = raw.amount.map { ($0, raw.written.amount) }
                ?? raw.balanceAssertion.map { ($0, raw.written.assertion) }
            if let (amount, digits) = counted, let digits {
                places[amount.commodity] = max(places[amount.commodity] ?? 0, digits)
            }
        }
        return postings.map { raw in
            guard raw.written.isCalculated, let amount = raw.amount else { return raw }
            var posting = raw
            let scale = places[amount.commodity] ?? 0
            posting.amount = Amount(
                quantity: rounded(amount.quantity, scale: scale),
                commodity: amount.commodity,
                commodityIsPrefix: amount.commodityIsPrefix,
            )
            posting.written.amount = scale
            return posting
        }
    }

    /// `quantity` rounded half to even at `scale` decimal places.
    static func rounded(_ quantity: Decimal, scale: Int) -> Decimal {
        var value = quantity
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .bankers)
        return result
    }

    /// Whether `raw` is a number with no commodity symbol written beside it,
    /// one a `D` line gives its commodity.
    static func writesNoSymbol(_ raw: String) -> Bool {
        var text = Substring(raw.trimmingCharacters(in: .whitespaces))
        if text.first == "-" || text.first == "+" { text = text.dropFirst().drop { $0.isWhitespace } }
        if text.hasPrefix("\"\"") { text = text.dropFirst(2).drop { $0.isWhitespace } }
        let number = String(text)
        guard let first = number.first, opensNumber(first) else { return false }
        return endOfNumber(in: number) == number.endIndex
    }
}
