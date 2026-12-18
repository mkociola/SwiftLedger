// MARK: - Field values with interpolation

import Foundation

/// The value a CSV rule assigns to a hledger field, as written, read into
/// the parts interpolation fills in.
///
/// hledger interpolates `%N` and `%NAME` (a CSV field by position or by the
/// name `fields` gave it), `%(NAME)` (the same, delimited from the text
/// after it), `\N` (a match group of the enclosing `if` rule) and `%{...}`
/// (an expression: a function call or a hledger field's value). Anything
/// else is text. Reading the template once, when the rules are read, is
/// what lets a mistake in an expression refuse the rules file at its line,
/// as hledger refuses it, rather than at the first record it reaches.
struct CSVTemplate {
    enum Part {
        case text(String)
        case value(CSVExpression)
    }

    var parts: [Part]

    /// A template that copies the CSV field at `position`, as a `fields`
    /// list assigns one.
    init(field position: Int) {
        parts = [.value(.csvField(String(position)))]
    }

    /// - Throws: `LedgerError.parseError` at `line` for an expression hledger
    ///   would refuse: an unknown function or field, the wrong number of
    ///   arguments, an unclosed `%{`.
    init(_ written: String, line: Int) throws {
        var parts: [Part] = []
        var text = ""
        var rest = Substring(written)
        while let first = rest.first {
            if first == "%" || first == "\\", let found = try Self.reference(in: rest, line: line) {
                if !text.isEmpty { parts.append(.text(text)) }
                text = ""
                parts.append(.value(found.expression))
                rest = found.rest
            } else {
                text.append(first)
                rest = rest.dropFirst()
            }
        }
        if !text.isEmpty { parts.append(.text(text)) }
        self.parts = parts
    }

    /// The reference opening `rest`, and what follows it, or `nil` when the
    /// `%` or `\` there opens none and is text.
    private static func reference(
        in rest: Substring, line: Int,
    ) throws -> (expression: CSVExpression, rest: Substring)? {
        let after = rest.dropFirst()
        if rest.first == "\\" {
            let digits = after.prefix(while: \.isASCIIDigit)
            guard let group = Int(digits) else { return nil }
            return (.group(group), after.dropFirst(digits.count))
        }
        if after.first == "{" {
            var parser = CSVExpression.Parser(text: after.dropFirst(), line: line)
            let expression = try parser.expression()
            try parser.expect("}")
            return (expression, parser.text)
        }
        guard let field = CSVExpression.fieldName(in: after) else { return nil }
        return (.csvField(field.name), field.rest)
    }

    /// The value for one record: each part filled in by `resolve`, which
    /// gives a reference's value already stripped of outer whitespace.
    func evaluate(_ resolve: (CSVExpression) throws -> String) rethrows -> String {
        try parts.map { part in
            switch part {
            case let .text(text): text
            case let .value(expression): try resolve(expression)
            }
        }.joined()
    }

    /// The hledger fields the template reads through `%{NAME}`, however
    /// deep in an expression.
    var hledgerFields: [String] {
        parts.flatMap { part -> [String] in
            guard case let .value(expression) = part else { return [] }
            return expression.hledgerFields
        }
    }
}

/// A reference interpolation fills in, or an expression inside `%{...}`.
indirect enum CSVExpression {
    /// Quoted text.
    case literal(String)
    /// A whole number, which hledger 2.0 reads as a 64-bit `Int`, wrapping
    /// round past the largest, and shows without leading zeros.
    case number(Int)
    /// A CSV field by position or name, `_N` naming a merged row.
    case csvField(String)
    /// A match group of the enclosing `if` rule, from 1.
    case group(Int)
    /// A hledger field's value, by its name.
    case hledgerField(String)
    /// One of hledger's functions with its arguments.
    case call(CSVFunction, [CSVExpression])

    var hledgerFields: [String] {
        switch self {
        case let .hledgerField(name): [name]
        case let .call(_, arguments): arguments.flatMap(\.hledgerFields)
        case .literal, .number, .csvField, .group: []
        }
    }

    /// The CSV field name a `%` reference opens with, `(NAME)` delimited or
    /// a run of letters, digits, `_` and `-`, and the text after it.
    static func fieldName(in text: Substring) -> (name: String, rest: Substring)? {
        if text.first == "(", let close = text.firstIndex(of: ")") {
            return (String(text[text.index(after: text.startIndex) ..< close]), text[text.index(after: close)...])
        }
        let name = text.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        return name.isEmpty ? nil : (String(name), text.dropFirst(name.count))
    }

    /// Reads an expression the way hledger 2.0 reads one: a quoted string
    /// with `\"` for a quote and `\\` for a backslash, a number, a `%` field, a `\N` group, a hledger
    /// field's bare name, or a function call whose arguments are any of
    /// these.
    struct Parser {
        var text: Substring
        let line: Int

        mutating func expression() throws -> CSVExpression {
            skipSpaces()
            guard let first = text.first else { throw failure("an expression is missing") }
            if first == "\"" { return try .literal(quoted()) }
            if first == "%", let field = CSVExpression.fieldName(in: text.dropFirst()) {
                text = field.rest
                return .csvField(field.name)
            }
            if first == "\\" || first == "-" || first.isASCIIDigit {
                return try groupOrNumber()
            }
            let name = text.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard !name.isEmpty else { throw failure("unexpected '\(first)' in an expression") }
            text = text.dropFirst(name.count)
            skipSpaces()
            guard text.first == "(" else { return try .hledgerField(Self.hledgerField(String(name), line: line)) }
            text = text.dropFirst()
            return try call(String(name))
        }

        private mutating func call(_ name: String) throws -> CSVExpression {
            guard let function = CSVFunction(name: name) else {
                let known = CSVFunction.allCases.map(\.rawValue).joined(separator: ", ")
                throw failure("unknown function \"\(name)\" (known functions: \(known))")
            }
            var arguments: [CSVExpression] = []
            skipSpaces()
            if text.first == ")" { text = text.dropFirst() } else {
                while true {
                    try arguments.append(expression())
                    skipSpaces()
                    if text.first == "," { text = text.dropFirst(); continue }
                    try expect(")")
                    break
                }
            }
            try function.check(arguments, failure: failure)
            return .call(function, arguments)
        }

        private mutating func groupOrNumber() throws -> CSVExpression {
            if text.first == "\\" {
                let digits = text.dropFirst().prefix(while: \.isASCIIDigit)
                guard let group = Int(digits) else { throw failure("a '\\' has to name a match group") }
                text = text.dropFirst(digits.count + 1)
                return .group(group)
            }
            let sign = text.first == "-" ? "-" : ""
            let digits = text.dropFirst(sign.count).prefix(while: \.isASCIIDigit)
            guard !digits.isEmpty else { throw failure("a number is missing its digits") }
            text = text.dropFirst(sign.count + digits.count)
            let value = digits.reduce(0) { $0 &* 10 &+ ($1.wholeNumberValue ?? 0) }
            return .number(sign.isEmpty ? value : 0 &- value)
        }

        private mutating func quoted() throws -> String {
            var value = ""
            text = text.dropFirst()
            while let next = text.first {
                text = text.dropFirst()
                if next == "\"" { return value }
                if next == "\\", let escaped = text.first, escaped == "\"" || escaped == "\\" {
                    value.append(escaped)
                    text = text.dropFirst()
                } else {
                    value.append(next)
                }
            }
            throw failure("a quoted text is never closed")
        }

        mutating func expect(_ character: Character) throws {
            skipSpaces()
            guard text.first == character else { throw failure("expecting '\(character)' in an expression") }
            text = text.dropFirst()
        }

        private mutating func skipSpaces() {
            text = text.drop { $0 == " " || $0 == "\t" }
        }

        private func failure(_ message: String) -> LedgerError {
            LedgerError.parseError(line: line, message: message)
        }

        /// `name` when it is a hledger field an expression can read, which is
        /// any but an `-in` or `-out` amount.
        private static func hledgerField(_ name: String, line: Int) throws -> String {
            guard CSVRules.isHledgerField(name) else {
                throw LedgerError.parseError(
                    line: line,
                    message: "unknown hledger field \"\(name)\". To refer to a CSV field, write %\(name)",
                )
            }
            return name
        }
    }
}
