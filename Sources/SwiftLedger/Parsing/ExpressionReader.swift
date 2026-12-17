// MARK: - Reading and working out one amount expression

import Foundation

/// Reads an amount expression and works it out, as hledger 2.0 does.
///
/// The grammar is the manual's: `+`, `-`, `*` and `/` between amounts and
/// plain numbers, `*` and `/` before `+` and `-` and otherwise left to right,
/// parentheses, and a sign before a parenthesis that negates it, `-($1 +
/// $2)`. Each amount is read by the parser's own amount reader, once this has
/// found where it ends, so a symbol, a decimal mark or a digit group reads in
/// an expression exactly as it reads alone.
///
/// Where an amount ends is the one thing the two grammars need to agree on.
/// A symbol behind the number may hold a `/` but not open with one, so `10
/// kg/h` is ten of `kg/h` and `10/4` is a division. Inside parentheses a `)`
/// ends a symbol behind the number, so `(5 EUR)` is five euros, where `5)`
/// on its own is five of `)`.
///
/// Nothing is rounded on the way: a posting rounds what the whole expression
/// comes to (`JournalParser.roundingCalculated(_:)`), and a cost is kept as
/// it comes, so `$10 / 4 * 2` is $5 and `1 GBP @ $1 / 7` costs a seventh of
/// a dollar. A seventh is kept to the 38 digits a `Decimal` holds, where
/// hledger keeps 255, which only a repeating decimal shows. A file is
/// untrusted, so parentheses nest no deeper than `maximumDepth`, where hledger
/// reads any depth: the reader recurses for each, and a thread's stack runs
/// out not far past it. A result too large for a `Decimal` is refused rather
/// than read as one it is not.
struct ExpressionReader {
    static let maximumDepth = 32

    /// What a part of the expression comes to so far.
    private struct Value {
        var quantity: Decimal
        /// The symbol and its side, `nil` for a plain number.
        var commodity: (symbol: String, isPrefix: Bool)?
        /// The decimal places the amounts in it count toward the entry.
        var places: Int
    }

    private let raw: String
    private let parser: JournalParser
    private let style: JournalStyleCollector
    private let characters: [Character]
    private var position = 0
    private var depth = 0
    /// The symbol the latest amount wrote bare behind its number, which a
    /// refusal right after it names when it ends with a `/`.
    private var suffix = ""
    private var written: [(raw: String, shaped: JournalParser.ShapedAmount)] = []
    /// Whether the reader got past an operator or a parenthesis, which makes
    /// the text an expression and its refusal the one to report.
    private(set) var isExpression = false
    /// Whether the parentheses nested deeper than the reader goes, which is
    /// the refusal to report whatever else the text could be read as.
    private(set) var isTooDeep = false
    /// Whether it worked out an operation or closed a parenthesis before
    /// any refusal, which no amount does.
    private(set) var hasCombined = false

    init(raw: String, parser: JournalParser, style: JournalStyleCollector) {
        self.raw = raw
        self.parser = parser
        self.style = style
        characters = Array(raw)
    }

    /// The expression's value, unrounded, in its commodity, or in the `D`
    /// line's when it names none.
    mutating func read() throws -> JournalParser.CalculatedAmount {
        let value = try sum()
        skipSpaces()
        guard position == characters.count else { throw unexpected(expecting: "an operator") }
        var places = value.places
        var commodity = value.commodity
        if commodity == nil, let named = style.defaultCommodity {
            commodity = (named.commodity, named.commodityIsPrefix)
            places = max(places, style.defaultCommodityPlaces)
        }
        let amount = Amount(
            quantity: value.quantity,
            commodity: commodity?.symbol ?? "",
            commodityIsPrefix: commodity?.isPrefix ?? false,
        )
        return JournalParser.CalculatedAmount(amount: amount, places: places, written: written)
    }

    // MARK: Grammar

    private mutating func sum() throws -> Value {
        var value = try product()
        while let operation = nextOperator(in: "+-") {
            // Read before `combined` is called on `self`, which would
            // otherwise copy the reader, and every amount read since.
            let rhs = try product()
            value = try combined(value, operation, rhs)
            hasCombined = true
        }
        return value
    }

    private mutating func product() throws -> Value {
        var value = try factor()
        while let operation = nextOperator(in: "*/") {
            let rhs = try factor()
            value = try combined(value, operation, rhs)
            hasCombined = true
        }
        return value
    }

    /// A parenthesised expression, with a sign in front of it or not, or an
    /// amount, whose own sign the amount reader reads.
    private mutating func factor() throws -> Value {
        skipSpaces()
        let start = position
        var negates = false
        if let sign = current, sign == "-" || sign == "+" {
            position += 1
            skipSpaces()
            if current == "(" { negates = sign == "-" } else { position = start }
        }
        guard current == "(" else { return try amount() }
        guard depth < Self.maximumDepth else {
            isTooDeep = true
            throw refusal("its parentheses nest more than \(Self.maximumDepth) deep")
        }
        isExpression = true
        position += 1
        depth += 1
        var value = try sum()
        skipSpaces()
        guard current == ")" else { throw unexpected(expecting: "a closing parenthesis") }
        position += 1
        depth -= 1
        hasCombined = true
        if negates { value.quantity.negate() }
        return value
    }

    /// One amount: a sign, a symbol in front or a number with a symbol
    /// behind it, found here and read by `parseShapedAmount`.
    private mutating func amount() throws -> Value {
        let start = position
        if current == "-" || current == "+" {
            position += 1
            skipSpaces()
        }
        suffix = ""
        var namesSymbol = true
        if current == "\"" {
            namesSymbol = skipQuoted()
            try skipSignedNumber()
        } else if let first = current, JournalParser.opensNumber(first) {
            try skipNumber()
            namesSymbol = skipSuffix()
        } else {
            let symbolStart = position
            while let character = current, isSymbolCharacter(character) {
                position += 1
            }
            guard position > symbolStart else { throw unexpected(expecting: "an amount") }
            try skipSignedNumber()
        }
        let text = String(characters[start ..< position])
        let shaped = try parser.parseShapedAmount(text, lineNumber: 0, in: style)
        guard namesSymbol else {
            return Value(quantity: shaped.amount.quantity, commodity: nil, places: shaped.shape.fractionDigits)
        }
        written.append((text, shaped))
        return Value(
            quantity: shaped.amount.quantity,
            commodity: (shaped.amount.commodity, shaped.amount.commodityIsPrefix),
            places: shaped.shape.fractionDigits,
        )
    }

    // MARK: Arithmetic

    /// `lhs` and `rhs` combined by `operation`, refused where hledger 2.0
    /// refuses it. A plain number takes the other side's commodity. Of `*`
    /// and `/` one side has to be a plain number, which is a multiplier and
    /// counts no decimal places, so the side counted is the one naming a
    /// commodity, or the left when neither does: `10.00 / 3` is 3.33.
    private func combined(_ lhs: Value, _ operation: Character, _ rhs: Value) throws -> Value {
        let commodity = lhs.commodity ?? rhs.commodity
        if let left = lhs.commodity?.symbol, let right = rhs.commodity?.symbol {
            switch operation {
            case "+" where left != right, "-" where left != right:
                let verb = operation == "+" ? "add" : "subtract"
                throw refusal("can't \(verb) amounts with different commodities (\(left) and \(right))")
            case "*", "/":
                let verb = operation == "*" ? "multiply" : "divide"
                throw refusal("can't \(verb) two amounts with commodity symbols; "
                    + "one side of \(operation) should be a plain number")
            default: break
            }
        }
        guard operation == "*" || operation == "/" else {
            let sum = try exact(lhs.quantity, operation, rhs.quantity)
            return Value(quantity: sum, commodity: commodity, places: max(lhs.places, rhs.places))
        }
        if operation == "/", rhs.quantity.isZero { throw refusal("can't divide by zero") }
        let quantity = try multipliedOrDivided(lhs.quantity, operation, rhs.quantity)
        return Value(quantity: quantity, commodity: commodity, places: rhs.commodity == nil ? lhs.places : rhs.places)
    }

    private func exact(_ lhs: Decimal, _ operation: Character, _ rhs: Decimal) throws -> Decimal {
        var (left, right, result) = (lhs, rhs, Decimal())
        let error = operation == "+"
            ? NSDecimalAdd(&result, &left, &right, .bankers)
            : NSDecimalSubtract(&result, &left, &right, .bankers)
        return try checked(result, error)
    }

    /// A product or quotient. One too small for a `Decimal` is zero without
    /// being worked out, since `NSDecimalMultiply` answers it with a wrong
    /// number rather than an underflow, and no entry writes the hundred
    /// decimal places it would take to tell it from zero.
    private func multipliedOrDivided(_ lhs: Decimal, _ operation: Character, _ rhs: Decimal) throws -> Decimal {
        guard !lhs.isZero else { return 0 }
        let magnitude = operation == "*"
            ? Self.leadingPlace(lhs) + Self.leadingPlace(rhs) + 1
            : Self.leadingPlace(lhs) - Self.leadingPlace(rhs)
        guard magnitude >= -100 else { return 0 }
        var (left, right, result) = (lhs, rhs, Decimal())
        let error = operation == "*"
            ? NSDecimalMultiply(&result, &left, &right, .bankers)
            : NSDecimalDivide(&result, &left, &right, .bankers)
        return try checked(result, error)
    }

    /// The power of ten of `value`'s leading digit: 2 for 123, -3 for 0.001.
    private static func leadingPlace(_ value: Decimal) -> Int {
        value.exponent + value.significand.description.count - 1
    }

    private func checked(_ result: Decimal, _ error: NSDecimalNumber.CalculationError) throws -> Decimal {
        guard error != .overflow, !result.isNaN else { throw refusal("its result is too large") }
        return result
    }

    // MARK: Scanning

    private var current: Character? {
        position < characters.count ? characters[position] : nil
    }

    /// Skips the spaces hledger 2.0 allows around operators: tabs and the
    /// Unicode space separators, but no line or paragraph separator.
    private mutating func skipSpaces() {
        while let character = current, character.unicodeScalars.allSatisfy(Self.isSpace) {
            position += 1
        }
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\t" || scalar.properties.generalCategory == .spaceSeparator
    }

    /// The operator next past any spaces, consumed, when it is one of
    /// `operators`.
    private mutating func nextOperator(in operators: String) -> Character? {
        skipSpaces()
        guard let character = current, operators.contains(character) else { return nil }
        position += 1
        isExpression = true
        return character
    }

    /// Whether `character` can stand in a bare symbol here: what a bare
    /// symbol may hold anywhere (`JournalParser.isBareSymbol(_:)`), less a
    /// `)` inside parentheses, which closes them.
    private func isSymbolCharacter(_ character: Character) -> Bool {
        JournalParser.isBareSymbol(String(character)) && !(depth > 0 && character == ")")
    }

    /// Skips a symbol in double quotes, and says whether it names one: `""`
    /// names none, and the number behind it is plain. An unclosed quote is
    /// left for the amount reader to refuse.
    private mutating func skipQuoted() -> Bool {
        let closing = characters[(position + 1)...].firstIndex(of: "\"") ?? characters.count - 1
        defer { position = closing + 1 }
        return closing > position + 1
    }

    private mutating func skipSignedNumber() throws {
        skipSpaces()
        if current == "-" || current == "+" {
            position += 1
            skipSpaces()
        }
        try skipNumber()
    }

    /// Skips the number at the reader's position, as far as
    /// `JournalParser.endOfNumber(in:)` reads one. Only the characters a
    /// number can hold are handed to it, so a long sum is read in one pass
    /// rather than once per number.
    private mutating func skipNumber() throws {
        var end = position
        while end < characters.count {
            let previous = end > position ? characters[end - 1] : nil
            guard Self.canContinueNumber(characters[end], after: previous) else { break }
            end += 1
        }
        let run = String(characters[position ..< end])
        let length = run.distance(from: run.startIndex, to: JournalParser.endOfNumber(in: run))
        guard length > 0 else { throw unexpected(expecting: "a number") }
        position += length
    }

    private static func canContinueNumber(_ character: Character, after previous: Character?) -> Bool {
        character.isASCIIDigit || ".,eE".contains(character) || JournalParser.onlyGroups(character)
            || "+-".contains(character) && (previous == "e" || previous == "E")
    }

    /// Skips the symbol behind a number, and says whether there was one. One
    /// opening `/` is no symbol but a division.
    private mutating func skipSuffix() -> Bool {
        let afterNumber = position
        skipSpaces()
        if current == "\"" { return skipQuoted() }
        let start = position
        while let character = current, isSymbolCharacter(character), position > start || character != "/" {
            position += 1
        }
        guard position > start else {
            position = afterNumber
            return false
        }
        suffix = String(characters[start ..< position])
        return true
    }

    // MARK: Refusals

    private func refusal(_ reason: String) -> LedgerError {
        LedgerError.unreadableAmount(raw, reason: reason)
    }

    /// A refusal of what stands at the reader's position, worded as hledger
    /// words it, or, right behind a symbol ending with `/`, with hledger's
    /// explanation of what that `/` was read as.
    private mutating func unexpected(expecting expected: String) -> LedgerError {
        if suffix.hasSuffix("/"), current != nil {
            isExpression = true
            return refusal("this / is read as part of the commodity symbol \(suffix); "
                + "to divide, write a space before it (eg 10 EUR / 4)")
        }
        let found = current.map { "'\($0)'" } ?? "end of the amount"
        return refusal("unexpected \(found), expecting \(expected)")
    }
}
