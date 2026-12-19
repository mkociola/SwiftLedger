// MARK: - Where the pieces of an amount field close

import Foundation

/// Where the marks that close a piece of an amount field next stand, for
/// `JournalParser.scanAmountField(_:)`, which asks from one opening mark
/// after another, left to right.
///
/// Each answer is kept for as long as it holds, so the field is read through
/// a few times and no more. Searching afresh from every opening mark made a
/// posting line of twenty thousand `{` with nothing to close them, in a file
/// anyone may have written, take the square of its length to refuse.
struct ClosingMarks {
    let field: String
    /// For a mark, the first one found at or after `from`.
    private var marks: [String: (from: String.Index, range: Range<String.Index>?)] = [:]
    /// For quotes before a `{` being odd or even in number, the first `}`
    /// at or after `from` that the same number of quotes stands before.
    private var braces: [Bool: (from: String.Index, close: String.Index?)] = [:]
    /// Whether the quotes before `upTo` are odd in number.
    private var quotes: (upTo: String.Index, odd: Bool)
    /// The `)` that closes each `(`, counted as nested groups are, with no
    /// `;` between them. Worked out when first asked for.
    private var groups: [String.Index: String.Index]?

    init(_ field: String) {
        self.field = field
        quotes = (field.startIndex, false)
    }

    /// The end of the first `mark` at or after `index`.
    mutating func end(of mark: String, from index: String.Index) -> String.Index? {
        if let known = marks[mark], known.from <= index, known.range.map({ $0.lowerBound >= index }) ?? true {
            return known.range?.upperBound
        }
        let range = field[index...].range(of: mark)
        marks[mark] = (index, range)
        return range?.upperBound
    }

    /// The end of the `{…}` or `{{…}}` opening at `index`, past a quoted
    /// label, or `nil` when it is not closed.
    ///
    /// A `}` closes it when an even number of quotes stands between the
    /// two, which is to say as many before the one as before the other,
    /// odd or even.
    mutating func closingBrace(from index: String.Index) -> String.Index? {
        if index < quotes.upTo { quotes = (field.startIndex, false) }
        for character in field[quotes.upTo ..< index] where character == "\"" {
            quotes.odd.toggle()
        }
        quotes.upTo = index
        let close: String.Index?
        if let known = braces[quotes.odd], known.from <= index, known.close.map({ $0 > index }) ?? true {
            close = known.close
        } else {
            // The label is spelled out: a trailing closure resolves to
            // `firstIndex(outsideQuotes:)`, which reads the quotes itself.
            var quoted = false
            close = field[index...].firstIndex(where: { character in
                if character == "\"" { quoted.toggle() }
                return !quoted && character == "}"
            })
            braces[quotes.odd] = (index, close)
        }
        guard let close else { return nil }
        let next = field.index(after: close)
        guard field[index...].dropFirst().first == "{" else { return next }
        return next < field.endIndex && field[next] == "}" ? field.index(after: next) : nil
    }

    /// The end of the group the `(` at `index` opens, past the groups
    /// nested in it, or `nil` when a `;` or the field's end comes first.
    mutating func closingParenthesis(from index: String.Index) -> String.Index? {
        if let groups { return groups[index] }
        var found: [String.Index: String.Index] = [:]
        var open: [String.Index] = []
        for position in field.indices {
            switch field[position] {
            case "(": open.append(position)
            case ")": if let start = open.popLast() { found[start] = field.index(after: position) }
            // No group still open closes before the comment.
            case ";": open = []
            default: break
            }
        }
        groups = found
        return found[index]
    }
}
