// MARK: - Posting amount parsing

import Foundation

extension JournalParser {
    /// An amount and the shape the file wrote its number in. Neither is
    /// recoverable from the other: a `Decimal` normalises its own scale and
    /// remembers no marks, and the text alone is not a number until something
    /// decides what its marks mean.
    struct ShapedAmount {
        var amount: Amount
        var shape: NumberShape
    }

    /// Parses an amount string such as `$100`, `-$50`, `$-50`, `100 USD`, `100.00`.
    ///
    /// The shape of the number is dropped here. Everything inside the parser
    /// calls `parseShapedAmount` instead and hands the shape to the style
    /// collector, so that what the file teaches about a commodity comes from
    /// the same reading that produced the value.
    func parseAmount(_ raw: String, lineNumber: Int) throws -> Amount {
        try parseShapedAmount(raw, lineNumber: lineNumber).amount
    }

    /// Parses an amount and reports how its number was written.
    ///
    /// The commodity sits in front of the number (`$100`, `-$50`, `$-50`) or
    /// behind it (`100 USD`, `1.000,00 EUR`), and the number itself is read by
    /// `scanNumber`, which takes digits and marks and nothing else. Anything
    /// it refuses is `LedgerError.invalidAmount`, carrying the text as the
    /// file wrote it. Where in the file it was written is added by the caller,
    /// which is why the line number handed in here goes unused: a posting's
    /// amount is located against the posting's own line by `parseTransaction`,
    /// while the sample amount of a `D` directive belongs to no entry at all.
    ///
    /// Validating the number rather than trusting `Decimal(string:)` is the
    /// point of this path. That initialiser keeps the longest prefix that
    /// parses and drops the rest in silence, so `$1x2y` used to load as 1,
    /// and a journal of such amounts balanced and reported figures nobody
    /// had written (issue #18). Scientific E notation, `$1E3`, is read on
    /// purpose, as hledger 2.0 reads it (`scanNumber`).
    ///
    /// `style` is what the file has declared above this amount, which is what
    /// a lone mark is read by (see `scanNumber`). An amount read on its own,
    /// as `parseAmount` reads one, has no file above it, and a lone mark in
    /// it divides.
    ///
    /// `isSample` is true for the sample amount of a `D`, `commodity` or
    /// `format` line, which hledger 2.0 reads a lone mark in by a
    /// `decimal-mark` line above it but does not refuse for dividing by the
    /// other mark (`commodity 1,000.00 EUR` under `decimal-mark ,`), nor for
    /// a symbol in front opening `(` or one behind opening `/`
    /// (`commodity (A)1.00`). A posting's amount, price and assertion are
    /// held to both.
    func parseShapedAmount(
        _ raw: String,
        lineNumber _: Int,
        in style: JournalStyleCollector = JournalStyleCollector(),
        isSample: Bool = false,
    ) throws -> ShapedAmount {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw LedgerError.invalidAmount(raw) }

        var str = trimmed
        var sign = Decimal(1)
        /// A space after the sign is layout too. Left on, it sent `- 100` down
        /// the prefix path as a commodity made of that space, where `-100` is
        /// a bare number.
        func takeSign() {
            if str.hasPrefix("-") { sign.negate() }
            if str.hasPrefix("-") || str.hasPrefix("+") { str.removeFirst() }
            str = str.trimmingCharacters(in: .whitespaces)
        }
        takeSign()
        // Empty quotes name no commodity, and hledger reads the number behind
        // them as a bare one, its own sign included, so they come off here
        // too: `"" -5` is -5, as `$-5` is.
        if str.hasPrefix("\"\"") {
            str = str.dropFirst(2).trimmingCharacters(in: .whitespaces)
            takeSign()
        }

        guard let first = str.first else { throw LedgerError.invalidAmount(raw) }
        let reading = Reading(raw: raw, style: style, isStrict: !isSample)
        if Self.opensNumber(first) {
            return try parseSuffixCommodityAmount(str, sign: sign, reading: reading)
        }
        return try parsePrefixCommodityAmount(str, sign: sign, reading: reading)
    }

    /// What reading one amount needs besides its text: the text as the file
    /// wrote it, which every refusal names, the declarations above it, and
    /// whether it is held to hledger 2.0's stricter rules (see `isSample`).
    private struct Reading {
        var raw: String
        var style: JournalStyleCollector
        var isStrict: Bool

        /// The decimal mark declared for `commodity`, strict only below a
        /// `decimal-mark` line, the one directive hledger 2.0 holds numbers to.
        func declared(for commodity: String?) -> DeclaredMark? {
            style.declaredDecimalMark(for: commodity).map {
                DeclaredMark(mark: $0, isStrict: isStrict && style.decimalMarkDirective != nil)
            }
        }
    }

    /// `$100`, `$-50`, `€1.000,00`: the commodity runs up to the first
    /// space or character that could open a number, and everything after it
    /// is the number, its own sign included.
    ///
    /// Everything, which is what makes `$100 USD` invalid rather than 100. A
    /// prefixed amount names its commodity once, so text left over after
    /// the digits is not a second commodity, it is a typo. A space between
    /// digits is a group mark, so `$1 000` is a thousand, as hledger 2.0
    /// reads it (`onlyGroups`).
    ///
    /// A space between the two is layout and no part of the name, the same as
    /// behind the number: `USD 100` is a hundred `USD`, as hledger reads it.
    /// Kept in the name, it made `USD 100` and `USD100` two commodities, and
    /// an entry rebuilt by a caller that spelled it `USD` stopped netting
    /// against every other entry in the file. `CommodityFormat` records that
    /// the file writes the space, so a rebuilt entry still gets it back.
    ///
    /// A symbol in double quotes runs to its closing quote instead, so
    /// `"Mutual Fund" 10` is ten of `Mutual Fund`, digits and all (see
    /// `quotedSymbol`). A bare symbol holds none of the characters hledger
    /// quotes for (`isBareSymbol`), so `E R100` and `E*R100` are no amount
    /// here either, as hledger refuses them (issue #112).
    ///
    /// The name cannot be empty. The caller has taken one sign off already,
    /// so in `--5` or `+-5` the second stands where the commodity would, and
    /// read on it made five of a commodity called nothing. hledger refuses
    /// these and still reads a sign on each side of a commodity, `-$-5`.
    ///
    /// Nor can a bare name open with `(`, which hledger 2.0 reads as opening
    /// an amount expression: `(A) 10` is refused there and here, and `"(A)"
    /// 10` is ten of `(A)` in both.
    private func parsePrefixCommodityAmount(_ str: String, sign: Decimal, reading: Reading) throws -> ShapedAmount {
        let raw = reading.raw
        let commodity: String
        var numberText: String
        if let quoted = try Self.quotedSymbol(opening: str[...], raw: raw) {
            (commodity, numberText) = (quoted.symbol, quoted.rest.trimmingCharacters(in: .whitespaces))
        } else {
            let commodityEnd = str.firstIndex(where: Self.endsPrefixSymbol) ?? str.endIndex
            commodity = String(str[..<commodityEnd])
            numberText = str[commodityEnd...].trimmingCharacters(in: .whitespaces)
            guard Self.isBareSymbol(commodity) else { throw LedgerError.invalidAmount(raw) }
            if reading.isStrict, commodity.hasPrefix("(") {
                throw LedgerError.unreadableAmount(raw, reason: "a commodity symbol written before the number "
                    + "cannot begin with '(' unless it is in double quotes, as in '\"(A)\" 10'")
            }
        }
        guard !commodity.isEmpty else { throw LedgerError.invalidAmount(raw) }
        var adjustedSign = sign
        if numberText.hasPrefix("-") {
            adjustedSign *= -1
            numberText = String(numberText.dropFirst())
        } else if numberText.hasPrefix("+") {
            numberText = String(numberText.dropFirst())
        }

        let number = try Self.scanNumber(
            numberText.trimmingCharacters(in: .whitespaces),
            declared: reading.declared(for: commodity),
            raw: raw,
        )
        return ShapedAmount(
            amount: Amount(
                quantity: adjustedSign * number.magnitude,
                commodity: commodity,
                commodityIsPrefix: true,
            ),
            shape: number.shape,
        )
    }

    /// `100 USD`, `10 AAPL`, `12,50 EUR`, and a bare `100`: the number is the
    /// leading run of digits and marks, and what follows it names the
    /// commodity.
    ///
    /// A remainder beginning where the number could have carried on means the
    /// run stopped short rather than the commodity starting, so `1  000 EUR`
    /// and `1-2` are invalid instead of a thousandth of what was meant and a
    /// commodity called `-2`; with one space, `1 000 EUR` is a thousand,
    /// grouped (`onlyGroups`). A remainder a bare symbol could not be is
    /// refused as well (`isBareSymbol`): neither ledger-cli nor hledger lets
    /// an unquoted symbol hold a digit, so `1x2y` is a number someone
    /// mistyped rather than one unit of `x2y` (`1e5` is E notation), and
    /// hledger lets it hold no space, `*`, `-` or `.` either, so `100 E R`
    /// and `100 E-R` are no amount (issue #112). A remainder that is
    /// empty is a bare number, which is in the commodity the latest `D` line
    /// above it names, on the side that line's sample put it, and in no
    /// commodity at all where no such line stands above it, as hledger reads
    /// both (`JournalStyleCollector.defaultCommodity`). It used to be read as
    /// `USD` either way (issue #39). A remainder in double quotes is the symbol
    /// between them, whatever it holds, and nothing may follow the closing
    /// quote: `10 "A"B` is refused, as hledger refuses it (`quotedSymbol`).
    /// Nor may a bare one open with `/`, which hledger 2.0 reads as dividing
    /// the number: `10 /kg` is refused there and here, `10 "/kg"` is ten of
    /// `/kg` in both, and so is `10 km/`.
    private func parseSuffixCommodityAmount(_ str: String, sign: Decimal, reading: Reading) throws -> ShapedAmount {
        let raw = reading.raw
        let end = Self.endOfNumber(in: str)
        var remainder = String(str[end...]).trimmingCharacters(in: .whitespaces)
        if let quoted = try Self.quotedSymbol(opening: remainder[...], raw: raw) {
            guard quoted.rest.isEmpty else { throw LedgerError.invalidAmount(raw) }
            remainder = quoted.symbol
        } else if Self.cutsNumberShort(remainder) || !Self.isBareSymbol(remainder) {
            throw LedgerError.invalidAmount(raw)
        } else if reading.isStrict, remainder.hasPrefix("/") {
            throw LedgerError.unreadableAmount(raw, reason: "a commodity symbol written after the number "
                + "cannot begin with '/' unless it is in double quotes, as in '10 \"/kg\"'")
        }
        let number = try Self.scanNumber(
            String(str[..<end]),
            declared: reading.declared(for: remainder.isEmpty ? nil : remainder),
            raw: raw,
        )
        let named = remainder.isEmpty ? reading.style.defaultCommodity : nil
        return ShapedAmount(
            amount: Amount(
                quantity: sign * number.magnitude,
                commodity: named?.commodity ?? remainder,
                commodityIsPrefix: named?.commodityIsPrefix ?? false,
            ),
            shape: number.shape,
        )
    }

    /// Whether `character` ends a bare symbol written in front of the
    /// number: one that can open the number, its sign, or a space, which is
    /// layout. A comma does not, as hledger reads it (`opensNumber`). A stray
    /// `\r` does not either, and is left in the name for `Transaction.init`
    /// to refuse by name. A digit carrying a combining mark does: hledger
    /// reads code points and ends the symbol at the digit, and the number
    /// then refuses the mark, where kept in the symbol `$1\u{0301},000` was
    /// a thousand of a commodity holding a digit.
    private static func endsPrefixSymbol(_ character: Character) -> Bool {
        let opensWithDigit = character.unicodeScalars.first.map { ("0" ... "9").contains($0) } ?? false
        return opensNumber(character) || opensWithDigit || character == "-" || character == "+"
            || character != "\r" && character.isWhitespace
    }

    /// Whether what follows a number could have been part of it, which means
    /// the digits stopped short rather than the commodity starting.
    private static func cutsNumberShort(_ remainder: String) -> Bool {
        guard let first = remainder.first else { return false }
        return opensNumber(first) || first == "-" || first == "+"
    }
}

extension Character {
    /// `0` through `9`, and nothing else.
    ///
    /// `isNumber` on its own is true of `½`, of `²` and of the digits of every
    /// other script, none of which `Decimal(string:)` reads. A range test over
    /// `"0" ... "9"` is worse than either half: a `Character` compares as the
    /// string it is, so `5` with a combining acute sorts inside that range,
    /// passes every check the scanner makes and reaches `Decimal(string:)`,
    /// which keeps the 5 and drops the accent along with the rest of the
    /// number.
    var isASCIIDigit: Bool {
        isASCII && isNumber
    }
}
