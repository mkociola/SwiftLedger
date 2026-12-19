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
    /// A brace that opens no interval is a character, where ICU refuses it.
    ///
    /// POSIX matches the longest of the alternatives that start at the same
    /// place, where ICU takes the first that matches. That changes no answer
    /// to whether a pattern matches, only what a match group or `replace`
    /// takes, and is left as ICU has it.
    ///
    /// - Throws: `PatternError` for what ICU reads and POSIX does not, which
    ///   hledger refuses: a group opening with `(?`, a quantifier straight
    ///   after another, `a+?` or `a++`, an empty alternative, `x|` or
    ///   `(|x)`, and a backslash at the end.
    static func icu(posix pattern: String) throws -> String {
        var rest = pattern[...]
        var result = ""
        // What came last: nothing, `(`, `|`, a quantifier, or anything else.
        var last: Character = "("
        while let character = rest.popFirst() {
            switch character {
            case "\\":
                guard let next = rest.popFirst() else { throw PatternError() }
                result += escaped(next)
                last = "a"
            case "[":
                result += bracketExpression(&rest)
                last = "a"
            case "{":
                // Only an interval, `{2}`, `{2,}` or `{2,5}`, is one; any
                // other brace is the character, as hledger reads `{in`, and
                // a lot subaccount's name holds two. One that opens with a
                // number and is never closed is left for ICU to refuse.
                if let interval = rest.prefixMatch(of: /\d+(,\d*)?\}/) {
                    guard last != "*" else { throw PatternError() }
                    result += "{" + interval.output.0
                    rest = rest[interval.range.upperBound...]
                    last = "*"
                } else {
                    result += rest.first?.isNumber == true ? "{" : #"\{"#
                    last = "a"
                }
            case "}":
                result += #"\}"#
                last = "a"
            default:
                last = try token(character, after: last, opensGroup: result.last == "(")
                result.append(character)
            }
        }
        guard last != "|" else { throw PatternError() }
        return result
    }

    /// What `character` leaves as the last thing read, after `last`, or
    /// `PatternError` where POSIX takes no such character there: a
    /// quantifier after another or opening a group, `(?`, and `|` or `)`
    /// that closes an empty alternative. An empty group, `()`, is read.
    private static func token(_ character: Character, after last: Character, opensGroup: Bool) throws -> Character {
        switch character {
        case "*", "+", "?":
            guard last != "*", !(character == "?" && last == "(" && opensGroup) else { throw PatternError() }
            return "*"
        case "|":
            guard last != "|", last != "(" else { throw PatternError() }
            return "|"
        case ")":
            guard last != "|" else { throw PatternError() }
            return "a"
        case "(":
            return "("
        default:
            return "a"
        }
    }

    private static let classes: Set = [
        "alnum", "alpha", "blank", "cntrl", "digit", "graph", "lower", "print", "punct", "space", "upper", "xdigit",
    ]

    /// A pattern hledger's POSIX regular expressions refuse.
    struct PatternError: Error {}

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
                let name = rest.dropFirst().prefix { $0 != ":" }
                // A class POSIX does not name matches nothing, as hledger
                // reads `[[:foo:]]`, where ICU refuses it.
                let isUnknown = marker == ":" && !Self.classes.contains(String(name))
                result += isUnknown ? #"[^\s\S]"# : "[" + rest[..<end.upperBound]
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
