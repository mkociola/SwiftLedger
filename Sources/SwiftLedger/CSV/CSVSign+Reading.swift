// MARK: - Which signs hledger reads in an amount field

import Foundation

extension CSVSign {
    /// Whether hledger 2.0 reads the signs of `text`, an amount field's whole
    /// value once a rule has put it together.
    ///
    /// hledger simplifies the signs from the front, a step at a time, and
    /// stops at the first step that is not one of these: a `+` is dropped,
    /// parentheses around the amount negate it, and `-(` with its `)` is
    /// dropped. `--` and `-+` are the last step, read as no sign and as a
    /// minus, and what follows them is read as it is, with one sign at most
    /// and none after a symbol. So `--5` and `-(5)` are 5, `---5` is -5, and
    /// `--(5)`, `----5` and `- -5` are refused, as `amount -%amount` refuses
    /// a field holding `-(5)`. An amount expression is not simplified at
    /// all: `-5 + 1` is read, and `--5 + 1` refused.
    static func reads(_ text: String) -> Bool {
        let amount = text.prefix { !"@{=;".contains($0) }
        guard holdsOperator(amount) else {
            // Parentheses negate an amount with nothing after it, and are
            // no number in front of a cost: hledger refuses `(5) @ $2`.
            let bare = amount.trimmingCharacters(in: .whitespaces)
            return !(bare.hasPrefix("(") && bare.hasSuffix(")") && amount.count < text.count)
                && readsSteps(Substring(text))
        }
        let signed = text.first.map { "+-".contains($0) } == true ? text.dropFirst() : Substring(text)
        return signed.first(where: { $0 != " " }).map { !"+-".contains($0) } ?? true
    }

    /// The steps are taken in a loop over the one field, the minus that
    /// parentheses put in front of what they hold kept as `minus` rather
    /// than written into a copy: a call and a copy for each sign would let a
    /// field of nothing but signs run the stack out. The closing parenthesis
    /// is cut off at an index, since `dropLast()` counts the whole of a
    /// `Substring` to take one character off it.
    private static func readsSteps(_ field: Substring) -> Bool {
        var rest = field
        var minus = false
        while let first = rest.first {
            let closed = rest.last == ")"
            let inner = closed ? rest[..<rest.index(before: rest.endIndex)] : rest
            if !minus, first == "+" {
                rest = rest.dropFirst().drop { $0 == " " }
            } else if !minus, first == "(", closed {
                rest = inner.dropFirst()
                minus = rest.first != "-"
                if !minus { rest = rest.dropFirst().drop { $0 == " " } }
            } else if minus, first == "(", closed {
                rest = inner.dropFirst().drop { $0 == " " }
                minus = false
            } else if !minus, first == "-", rest.dropFirst().first == "(", closed {
                rest = inner.dropFirst(2).drop { $0 == " " }
            } else {
                break
            }
        }
        let text = minus ? "-" + rest : rest
        if text.hasPrefix("--") { return isPlain(text.dropFirst(2), innerSigns: 0) }
        if text.hasPrefix("-+") { return isPlain(Substring(negated(text.dropFirst(2))), innerSigns: 0) }
        return isPlain(text, innerSigns: 1)
    }

    private static func negated(_ text: Substring) -> String {
        text.first == "-" ? String(text.dropFirst().drop { $0 == " " }) : "-" + text
    }

    /// Whether `text` writes a sign at most in front, and at most
    /// `innerSigns` after a symbol in front of the number. Text with no
    /// number in it is left for the amount reader.
    private static func isPlain(_ text: Substring, innerSigns: Int) -> Bool {
        guard text.contains(where: \.isASCIIDigit) else { return true }
        var rest = text
        if let sign = rest.first, "+-".contains(sign) { rest = rest.dropFirst().drop { $0 == " " } }
        guard let first = rest.first, !"+-( ".contains(first) || first == "(" && !rest.hasSuffix(")") else {
            return false
        }
        let symbol = rest.prefix { !$0.isASCIIDigit && !"+-.,(".contains($0) }
        let signs = rest[symbol.endIndex...].prefix { "+- ".contains($0) }.filter { $0 != " " }
        return signs.count <= innerSigns
    }

    /// Whether `amount` holds an operator after its first digit, as an
    /// amount expression does: a `*` or `/`, or a `+` or `-` that is not an
    /// exponent's sign, `5E-1`.
    static func holdsOperator(_ amount: Substring) -> Bool {
        var previous: Character?
        var beforePrevious: Character?
        for character in amount.drop(while: { !$0.isASCIIDigit }) {
            if "*/".contains(character) { return true }
            if "+-".contains(character),
               !("Ee".contains(previous ?? " ") && beforePrevious?.isASCIIDigit == true) { return true }
            if character != " " { (beforePrevious, previous) = (previous, character) }
        }
        return false
    }
}
