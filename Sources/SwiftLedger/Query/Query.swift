import Foundation

/// A query in hledger's query language, as the manual's "Queries" chapter
/// describes it, for the `assert` rules that are written in it.
///
/// Each term selects postings, except `balance:` and `change:`, which test
/// the rows a balance report sums them into, and `date:` and `depth:`, which
/// an `assert` rule reads as the report's period and depth. Postings inherit
/// their transaction's fields, so `desc:` selects every posting of a
/// matching entry.
indirect enum Query {
    case and([Query])
    // swiftlint:disable:next identifier_name
    case or([Query])
    case not(Query)
    case account(Pattern)
    case description(Pattern)
    case payee(Pattern)
    case note(Pattern)
    case code(Pattern)
    /// Matches the whole commodity symbol, unlike every other pattern.
    case commodity(Pattern)
    case tag(name: Pattern, value: Pattern?)
    case status(ClearingStatus)
    case real(Bool)
    /// One-letter account type codes, `ALERXCVGUM`.
    case type(Set<Character>)
    case amount(AmountTest)
    case date(PeriodExpression)
    case date2(PeriodExpression)
    /// Clips account names to `depth` parts, those `pattern` matches only
    /// when there is one.
    case depth(Pattern?, Int)
    case balance(AmountTest)
    case change(AmountTest)
    /// Matches a posting of an entry that has a posting the query matches.
    case anyPosting(Query)
    /// Matches a posting of an entry all of whose postings the query matches.
    case allPostings(Query)
    /// Any text field, or the date when the pattern is a period expression.
    case find(Pattern, PeriodExpression?)
}

/// A case-insensitive regular expression, matched anywhere in the text
/// unless written with anchors, as hledger matches one.
///
/// hledger's regular expressions are POSIX extended ones, written in the
/// ICU dialect `NSRegularExpression` reads before they are compiled
/// (`icu(posix:)`).
struct Pattern {
    let regex: NSRegularExpression

    init(_ source: some StringProtocol, whole: Bool = false) throws {
        // An empty pattern matches anything, and `NSRegularExpression` reads
        // an empty group as one.
        do {
            let source = source.isEmpty ? "(?:)" : try Self.icu(posix: String(source))
            regex = try NSRegularExpression(
                pattern: whole ? "^(?:\(source))$" : source, options: .caseInsensitive,
            )
        } catch {
            throw QueryError("This regular expression is invalid or unsupported, please correct it: \(source)")
        }
    }

    func matches(_ text: some StringProtocol) -> Bool {
        let text = String(text)
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

/// What an `amt:`, `balance:` or `change:` term compares an amount with.
///
/// A number written with a sign, or zero, is compared signed; otherwise the
/// magnitudes are compared. With a commodity, only an amount in it can
/// match.
struct AmountTest {
    enum Comparison: String, CaseIterable {
        case lessOrEqual = "<=", greaterOrEqual = ">=", less = "<", greater = ">", equal = "="
    }

    var comparison: Comparison
    var quantity: Decimal
    var signed: Bool
    var commodity: String?

    /// Reads `<=N`, `>N`, `N` and the rest, the number signed or not and
    /// its commodity symbol on either side of it, quoted or not.
    init(_ text: some StringProtocol) throws {
        var rest = Substring(text)
        comparison = Comparison.allCases.first { rest.hasPrefix($0.rawValue) } ?? .equal
        if rest.hasPrefix(comparison.rawValue) { rest = rest.dropFirst(comparison.rawValue.count) }
        // A second operator, `==` or `<>`, is no symbol.
        let isOperator = rest.first.map { "<>=".contains($0) } ?? false
        func take(_ predicate: (Character) -> Bool) -> Substring {
            let taken = rest.prefix(while: predicate)
            rest = rest.dropFirst(taken.count)
            return taken
        }
        let isSign: (Character) -> Bool = { $0 == "-" || $0 == "+" }
        var sign = take(isSign)
        let before = take { !$0.isNumber && !isSign($0) && $0 != " " }
        if sign.isEmpty { sign = take(isSign) }
        _ = take(\.isWhitespace)
        let number = take { $0.isNumber || $0 == "." }
        let after = rest.trimmingCharacters(in: .whitespaces)
        let written = before.isEmpty ? after : String(before)
        let symbol = written.trimmingCharacters(in: ["\""])
        // The number is digits with at most one decimal mark between them,
        // and a mark, `@`, `*`, `{`, `}` or `=` outside quotes is no symbol,
        // so `.5`, `5.` and `1=` are refused, as hledger refuses them.
        let parts = number.split(separator: ".", omittingEmptySubsequences: false)
        guard !isOperator, sign.count <= 1, parts.count <= 2, !parts.contains(where: \.isEmpty),
              let value = Decimal(string: String(number)), before.isEmpty || after.isEmpty,
              !symbol.contains(where: { $0.isNumber || isSign($0) }),
              written.first == "\"" || !written.contains(where: { ".@*{}=".contains($0) })
        else {
            throw QueryError(
                "could not parse \"\(text)\": expected a comparison operator followed by an "
                    + "optionally-signed number, with an optional commodity symbol",
            )
        }
        quantity = sign == "-" ? -value : value
        signed = !sign.isEmpty || value == 0
        commodity = symbol.isEmpty ? nil : symbol
    }

    /// Whether `amount` passes the test.
    func passes(_ amount: Amount) -> Bool {
        if let commodity, amount.commodity != commodity { return false }
        let actual = signed ? amount.quantity : abs(amount.quantity)
        switch comparison {
        case .lessOrEqual: return actual <= quantity
        case .greaterOrEqual: return actual >= quantity
        case .less: return actual < quantity
        case .greater: return actual > quantity
        case .equal: return actual == quantity
        }
    }

    /// Whether a sum held in several commodities passes: any one of them
    /// passing is enough.
    func passes(_ amounts: [Amount]) -> Bool {
        amounts.contains(where: passes)
    }
}

/// Why a query cannot be read, in hledger's words.
struct QueryError: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}
