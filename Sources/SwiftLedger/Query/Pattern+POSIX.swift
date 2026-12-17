// MARK: - hledger's regular expressions in the dialect NSRegularExpression reads

import Foundation

extension Pattern {
    /// `pattern`, a POSIX extended regular expression as hledger 2.0 reads
    /// one in a query and in a CSV rule, written in the ICU dialect
    /// `NSRegularExpression` reads.
    ///
    /// The two agree on most of what a journal writes, `[[:digit:]]`
    /// included, and differ on the backslash. In hledger a backslash makes
    /// the character after it literal, a letter or a digit as much as a
    /// `.`: `\d` is the letter `d`, never a digit, and `\1` is the digit `1`.
    /// Only the anchors are read otherwise: `\b` and `\B` for a word
    /// boundary and its absence, `\<` and `\>` for the start and the end of
    /// a word, and `` \` `` and `\'` for the start and the end of the text.
    /// Inside a bracket expression a backslash is itself, so `[\d]` is a
    /// backslash or a `d`. Read by ICU's rules, `if \d` in a rules file
    /// picked out every record with a digit where hledger picks out the ones
    /// with a `d`. A `[` or `&` inside a bracket expression is a character
    /// of the set too, where ICU reads a nested set and an intersection.
    ///
    /// POSIX matches the longest of the alternatives that start at the same
    /// place, where ICU takes the first that matches. That changes no answer
    /// to whether a pattern matches, only what a match group or `replace`
    /// takes, and is left as ICU has it.
    static func icu(posix pattern: String) -> String {
        var rest = pattern[...]
        var result = ""
        while let character = rest.popFirst() {
            switch character {
            case "\\":
                guard let next = rest.popFirst() else { result += #"\\"#; continue }
                result += escaped(next)
            case "[":
                result += bracketExpression(&rest)
            default:
                result.append(character)
            }
        }
        return result
    }

    /// What `\` followed by `character` stands for, outside a bracket
    /// expression.
    private static func escaped(_ character: Character) -> String {
        switch character {
        case "b", "B": "\\\(character)"
        case "<": #"\b(?=\w)"#
        case ">": #"\b(?<=\w)"#
        case "`": #"\A"#
        case "'": #"\z"#
        default: character.isLetter || character.isNumber ? String(character) : "\\\(character)"
        }
    }

    /// The bracket expression after the `[` just read, up to and with its
    /// closing `]`, taken off `rest`. A `]` straight after the `[` or the
    /// `^` is a character of the set, and a class, `[:digit:]`, an
    /// equivalence class or a collating element is copied as it is.
    private static func bracketExpression(_ rest: inout Substring) -> String {
        var result = "["
        if rest.first == "^" { result.append(rest.removeFirst()) }
        if rest.first == "]" { result += #"\]"#; rest.removeFirst() }
        while let character = rest.popFirst() {
            switch character {
            case "]":
                return result + "]"
            case "[":
                guard let marker = rest.first, ":.=".contains(marker), let end = rest.range(of: "\(marker)]") else {
                    result += #"\["#
                    continue
                }
                result += "[" + rest[..<end.upperBound]
                rest = rest[end.upperBound...]
            case "\\", "&":
                result += "\\\(character)"
            default:
                result.append(character)
            }
        }
        return result
    }
}
