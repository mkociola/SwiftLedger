// MARK: - Functions in `%{...}` expressions

import Foundation

/// The functions hledger 2.0 offers in a CSV rule's `%{...}` expression.
///
/// Each takes text and gives text, which is stripped of outer whitespace
/// like any interpolated value. The arguments are checked when the rules are
/// read, so a call hledger refuses refuses the rules file at its line.
enum CSVFunction: String, CaseIterable {
    case upper, lower, capitalize, capitalise, trim, negate, abs, concat, join, replace, substr
    case `default`

    init?(name: String) {
        self.init(rawValue: name)
    }

    /// How many arguments the function takes.
    private var arity: ClosedRange<Int> {
        switch self {
        case .upper, .lower, .capitalize, .capitalise, .trim, .negate, .abs: 1 ... 1
        case .concat, .default: 1 ... Int.max
        case .join: 2 ... Int.max
        case .replace: 3 ... 3
        case .substr: 2 ... 3
        }
    }

    /// Refuses a call hledger refuses: the wrong number of arguments, a
    /// `replace` pattern that is not quoted text or not a regular
    /// expression, a `substr` position that is not a number or is 0, or a
    /// length that is not a number or is negative.
    func check(_ arguments: [CSVExpression], failure: (String) -> LedgerError) throws {
        guard arity.contains(arguments.count) else {
            let wanted = arity.upperBound == Int.max ? "at least \(arity.lowerBound)" : "\(arity.upperBound)"
            let noun = arity.upperBound == 1 ? "argument" : "arguments"
            throw failure("\(rawValue) takes \(wanted) \(noun), but was given \(arguments.count)")
        }
        if self == .replace {
            guard case let .literal(pattern) = arguments[1], let regex = try? Self.regex(pattern) else {
                throw failure("replace's second argument has to be a regular expression in double quotes")
            }
            let groups = regex.numberOfCaptureGroups
            if let group = Self.groupReferences(in: arguments[2]).first(where: { $0 > groups }) {
                throw failure("replace's replacement refers to match group \\\(group), but the regular expression "
                    + "has only \(groups) group(s)")
            }
        }
        if self == .substr {
            let numbers = arguments.dropFirst().compactMap { argument in
                if case let .number(number) = argument { number } else { nil }
            }
            guard numbers.count == arguments.count - 1, numbers[0] != 0, numbers.dropFirst().allSatisfy({ $0 >= 0 })
            else {
                throw failure("substr's position should be a number other than 0 (1 is the first character, "
                    + "-1 the last), and its length a number, at least 0")
            }
        }
    }

    /// The result for arguments already evaluated, in order.
    func apply(_ values: [String]) -> String {
        switch self {
        case .concat: values.joined()
        case .join: values.dropFirst().filter { !$0.isEmpty }.joined(separator: values[0])
        case .default: values.first { !$0.isEmpty } ?? ""
        case .replace: Self.replaced(values[0], pattern: values[1], template: values[2])
        case .substr:
            Self.substring(values[0], start: Int(values[1]) ?? 1, length: values.count > 2 ? Int(values[2]) : nil)
        default: applied(to: values[0])
        }
    }

    /// The result of a function of one argument.
    private func applied(to value: String) -> String {
        switch self {
        case .upper: value.uppercased()
        case .lower: value.lowercased()
        case .capitalize, .capitalise: Self.capitalized(value)
        case .negate: CSVSign(value).negated
        case .abs: CSVSign(value).unsigned
        default: value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Each word's first letter in upper case and the rest in lower case,
    /// words being what runs of whitespace separate.
    private static func capitalized(_ text: String) -> String {
        var result = ""
        var startsWord = true
        for character in text {
            result += startsWord ? character.uppercased() : character.lowercased()
            startsWord = character.isWhitespace
        }
        return result
    }

    private static func replaced(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? regex(pattern) else { return text }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: CSVMatcher.template(template),
        )
    }

    /// The groups a replacement written as quoted text refers to, `\N` with
    /// every digit after the backslash, as hledger reads `\10` as group ten.
    private static func groupReferences(in replacement: CSVExpression) -> [Int] {
        guard case let .literal(replacement) = replacement else { return [] }
        return replacement.matches(of: /\\(\d+)/).map { Int($0.output.1) ?? .max }
    }

    /// `length` characters from `start`, 1 being the first and -1 the last,
    /// positions outside the text taken as its start or its end.
    private static func substring(_ text: String, start: Int, length: Int?) -> String {
        let characters = Array(text)
        let first = start < 0 ? max(characters.count + start, 0) : max(start - 1, 0)
        guard first < characters.count else { return "" }
        // Capped at the text's length, so a length near `Int.max` cannot
        // overflow the sum.
        let end = length.map { first + min(max($0, 0), characters.count) } ?? characters.count
        return String(characters[first ..< min(end, characters.count)])
    }

    static func regex(_ pattern: String) throws -> NSRegularExpression {
        try NSRegularExpression(pattern: CSVMatcher.posixPattern(pattern), options: .caseInsensitive)
    }
}

/// An amount's text read for its sign alone, as `negate`, `abs` and the
/// amount fields read it: a `-` or `+` in front, parentheses around it, or
/// either after a commodity symbol written in front of the number. The
/// number itself is not read, so its marks do not matter.
struct CSVSign {
    var isNegative = false
    /// The text with every sign taken off, the symbol in front kept.
    var unsigned: String
    private let written: String
    /// The signs in front of the amount and those after a symbol in front of
    /// the number, apart, since an amount field reads them apart.
    private var outer = Signs()
    private var inner = Signs()

    private struct Signs {
        var minus = false
        var parentheses = false
        var any = false
    }

    init(_ text: String) {
        written = text.trimmingCharacters(in: .whitespaces)
        var value = Self.strip(Substring(written), signs: &outer, keepingExpressions: true)
        let number = value.firstIndex { $0.isASCIIDigit || "-+(.,".contains($0) } ?? value.startIndex
        if number > value.startIndex {
            let symbol = value[..<number]
            value = symbol + Self.strip(value[number...], signs: &inner)
        }
        isNegative = [outer.minus, outer.parentheses, inner.minus, inner.parentheses].count(where: { $0 }) % 2 == 1
        unsigned = String(value)
    }

    /// The text with its sign flipped, or nothing when there is no number.
    var negated: String {
        unsigned.isEmpty ? "" : isNegative ? unsigned : "-" + unsigned
    }

    /// The text written with one sign at most, as hledger simplifies an
    /// amount field: `+5` is `5`, `(5)` is `-5`, `--5` and `-(5)` are `5`.
    /// Signs with nothing after them are kept as written, for the amount
    /// reader to refuse as hledger refuses them, and so are parentheses
    /// after a symbol, `$(5)`, which hledger 2.0 refuses in an amount field.
    /// Parentheses around an amount whose sign follows its symbol do not
    /// negate it there: hledger 2.0 reads `($-5)` as `$-5` and `($+5)` as
    /// `$5`, a `-` in front still counting.
    var simplified: String {
        guard !unsigned.isEmpty, !inner.parentheses else { return written }
        let negative = [outer.minus, outer.parentheses && !inner.any, inner.minus].count(where: { $0 }) % 2 == 1
        return negative ? "-" + unsigned : unsigned
    }

    /// `text` with the signs in front of it taken off and noted in `signs`.
    /// With `keepingExpressions`, parentheses around an amount expression,
    /// `(5 + 1)`, are kept: hledger 2.0 negates only an amount written in
    /// them, and reads `(5 + 1)` as 6 and `(5) - (1)` as 4.
    private static func strip(_ text: Substring, signs: inout Signs, keepingExpressions: Bool = false) -> Substring {
        var value = text
        while true {
            if value.first == "+" {
                value = value.dropFirst()
            } else if value.first == "-" {
                signs.minus.toggle()
                value = value.dropFirst()
            } else if value.first == "(", value.last == ")", !keepingExpressions || !isExpression(value) {
                signs.parentheses.toggle()
                value = value.dropFirst().dropLast()
            } else {
                return value
            }
            signs.any = true
            value = value.drop { $0 == " " }
        }
    }

    /// Whether `wrapped`, which opens with `(` and closes with `)`, holds an
    /// operator between two operands or is no single group: a `*` or `/`, a
    /// `+` or `-` after a number, a symbol or a `)` (but for an exponent's,
    /// `5E-1`), or a `)` that closes before the end, `(5) - (1)`.
    private static func isExpression(_ wrapped: Substring) -> Bool {
        var depth = 0
        var previous: Character?
        var beforePrevious: Character?
        for character in wrapped.dropFirst().dropLast() {
            switch character {
            case "(": depth += 1
            case ")" where depth == 0: return true
            case ")": depth -= 1
            case "*", "/": return true
            case "+", "-":
                guard let operand = previous, !"(+-*/".contains(operand) else { break }
                let isExponent = "Ee".contains(operand) && beforePrevious?.isASCIIDigit == true
                if !isExponent { return true }
            default: break
            }
            if character != " " { (beforePrevious, previous) = (previous, character) }
        }
        return false
    }
}
