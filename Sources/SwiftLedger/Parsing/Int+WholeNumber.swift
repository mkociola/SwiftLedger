import Foundation

extension Int {
    /// `text` as Haskell's `read` reads an `Int`, which hledger 2.0 reads a
    /// CSV rule's `skip` and `merge` counts and a `depth:` query with: in
    /// any parentheses, with a `-` and spaces in front, in decimal or as a
    /// `0x`, `0o` or `0b` literal, wrapping round past the largest `Int` as
    /// Haskell's does. So `(2)`, `- 1`, `0x2` and `02` are numbers, and
    /// `+1` and `1.0` are none.
    init?(wholeNumber text: some StringProtocol) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("("), trimmed.hasSuffix(")") {
            self.init(wholeNumber: trimmed.dropFirst().dropLast())
            return
        }
        var rest = trimmed[...]
        let isNegative = rest.first == "-"
        if isNegative { rest = rest.dropFirst().drop { $0.isWhitespace || $0.isNewline } }
        let radixes: [Character: Int] = ["x": 16, "o": 8, "b": 2]
        var radix = 10
        let prefix = rest.count > 2 && rest.first == "0" ? rest.dropFirst().first?.lowercased().first : nil
        if let named = prefix.flatMap({ radixes[$0] }) { (radix, rest) = (named, rest.dropFirst(2)) }
        guard !rest.isEmpty else { return nil }
        var value = 0
        for character in rest {
            guard character.isASCII, let digit = character.hexDigitValue, digit < radix else { return nil }
            value = value &* radix &+ digit
        }
        self = isNegative ? 0 &- value : value
    }
}
