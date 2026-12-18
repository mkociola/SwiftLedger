// MARK: - Matchers in `if` rules

import Foundation

/// One term of an `if` rule's condition: a regular expression tried, case
/// insensitively, against the whole record or one CSV field, perhaps negated.
///
/// The whole record is what hledger shows a matcher: its fields joined with
/// `,`, quotes and the space outside them gone, and every row of a merged
/// group joined the same way. A field the rules never named matches as the
/// empty text, so that common rules can serve CSV files of other layouts.
struct CSVMatcher {
    /// The CSV field matched, as `%` wrote it, or `nil` for the whole record.
    var field: String?
    var regex: NSRegularExpression
    var isNegated: Bool

    /// The terms of one matcher line, joined by `&&`, and whether the line
    /// opens with `&`, which ands it with the line above instead of starting
    /// an alternative of its own.
    ///
    /// - Throws: `LedgerError.parseError` at `line` for a pattern that is no
    ///   regular expression.
    static func line(_ text: String, line: Int) throws -> (terms: [CSVMatcher], andsAbove: Bool) {
        var rest = Substring(text).drop { $0 == " " || $0 == "\t" }
        let andsAbove = rest.first == "&"
        if andsAbove { rest = rest.dropFirst(rest.hasPrefix("&&") ? 2 : 1) }
        let terms = try rest.components(separatedBy: "&&").map { try term($0, line: line) }
        return (terms, andsAbove)
    }

    private static func term(_ text: String, line: Int) throws -> CSVMatcher {
        var rest = Substring(text).trimmingCharacters(in: .whitespaces)[...]
        let isNegated = rest.first == "!"
        if isNegated { rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" } }
        var field: String?
        if rest.first == "%", let reference = CSVExpression.fieldName(in: rest.dropFirst()) {
            field = reference.name.lowercased()
            rest = reference.rest.drop { $0 == " " || $0 == "\t" }
        }
        do {
            // hledger 2.0 reads a matcher opening with a quantifier as one
            // that matches nothing, where a query refuses it.
            let pattern = rest.first.map { "*+?".contains($0) } == true ? #"[^\s\S]"# : try posixPattern(String(rest))
            let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            return CSVMatcher(field: field, regex: regex, isNegated: isNegated)
        } catch {
            throw LedgerError.parseError(line: line, message: "\(rest) is not a regular expression")
        }
    }

    /// Whether the term holds for `record`, and the groups its pattern
    /// captured, which a negated term never has.
    func match(_ record: CSVRecordGroup) -> (holds: Bool, groups: [String]) {
        let text = field.map(record.rawField) ?? record.wholeRecord
        let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        guard !isNegated else { return (found == nil, []) }
        guard let found else { return (false, []) }
        let groups = (1 ..< max(found.numberOfRanges, 1)).map { index in
            Range(found.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
        return (true, groups)
    }

    /// `pattern`, a POSIX extended regular expression as hledger reads it,
    /// in the dialect `NSRegularExpression` reads (`Pattern.icu(posix:)`).
    static func posixPattern(_ pattern: String) throws -> String {
        try Pattern.icu(posix: pattern)
    }

    /// A replacement as hledger writes one, `\1` for a group, in the form
    /// `NSRegularExpression` reads, `$1`, with its own `\` and `$` escaped.
    static func template(_ replacement: String) -> String {
        NSRegularExpression.escapedTemplate(for: replacement)
            .replacingOccurrences(of: #"\\\\(\d)"#, with: "\\$$1", options: .regularExpression)
    }
}

/// The rows a record stands for, one unless a `merge` rule joined more, with
/// the names `fields` gave their columns.
struct CSVRecordGroup {
    var rows: [CSVRecord]
    var names: [String: Int]

    /// A field as the CSV holds it, by position or name, the first row's
    /// unless an `_N` suffix names a later one, or empty when there is none.
    ///
    /// A declared name wins over the suffix reading, so a field the rules
    /// named `amount_2` is that field and not the second row's `amount`.
    func rawField(_ reference: String) -> String {
        let name = reference.lowercased()
        if let position = Int(name) ?? names[name].map({ $0 + 1 }) { return value(row: 0, position: position) }
        guard let underscore = name.lastIndex(of: "_"), let row = Int(name[name.index(after: underscore)...]),
              row >= 2
        else { return "" }
        let base = String(name[..<underscore])
        guard let position = Int(base) ?? names[base].map({ $0 + 1 }) else { return "" }
        return value(row: row - 1, position: position)
    }

    /// A field stripped of outer whitespace, as interpolation inserts one.
    func field(_ reference: String) -> String {
        rawField(reference).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var wholeRecord: String {
        rows.flatMap(\.fields).joined(separator: ",")
    }

    private func value(row: Int, position: Int) -> String {
        guard rows.indices.contains(row), position >= 1, position <= rows[row].fields.count else { return "" }
        return rows[row].fields[position - 1]
    }
}
