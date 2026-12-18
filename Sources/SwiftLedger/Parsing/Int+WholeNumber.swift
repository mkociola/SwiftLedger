import Foundation

extension Int {
    /// `text` as Haskell's `read` reads an `Int`, which hledger 2.0 reads a
    /// CSV rule's `skip` and `merge` counts and a `depth:` query with: in
    /// any parentheses, with a `-` and spaces in front, in decimal or as a
    /// `0x`, `0o` or `0b` literal, wrapping round past the largest `Int` as
    /// Haskell's does. So `(2)`, `- 1`, `0x2` and `02` are numbers, and
    /// `+1` and `1.0` are none.
    init?(wholeNumber text: some StringProtocol) {
        // The parentheses are taken off in a loop over the one text: a call
        // and a copy for each pair would let a line of nothing but
        // parentheses, in a rules file anyone may have written, run the
        // stack out. The end is cut at an index, since `dropLast()` counts
        // the whole of a `Substring` to take one character off it.
        let isSpace = { (character: Character) in character.isWhitespace || character.isNewline }
        var rest = Substring(text)
        while true {
            rest = rest.drop(while: isSpace)
            while let last = rest.last, isSpace(last) {
                rest = rest[..<rest.index(before: rest.endIndex)]
            }
            guard rest.first == "(", rest.last == ")" else { break }
            rest = rest[rest.index(after: rest.startIndex) ..< rest.index(before: rest.endIndex)]
        }
        let isNegative = rest.first == "-"
        if isNegative { rest = rest.dropFirst().drop(while: isSpace) }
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
