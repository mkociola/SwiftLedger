import Foundation

/// An hledger 2.0 `assert` rule, `assert none|some[ PERIOD][  QUERY]`, and
/// the indented `skip` lines under it (manual, "assert directive").
///
/// The rule's line and its `skip` lines are kept in the journal as they are
/// written, and read again by `Ledger.checkAssertRules(today:)`. The parser
/// reads them only to refuse a file hledger refuses.
struct AssertRule {
    /// `some`: the rule asks for a matching row at each checkpoint; `none`,
    /// that there is none.
    var expectsRows: Bool
    var period: PeriodExpression?
    var query: Query
    var skips: [PeriodExpression] = []

    /// Whether `line` is an `assert` line, whatever follows the keyword.
    static func isRule(_ line: some StringProtocol) -> Bool {
        line.hasPrefix("assert") && (line.count == 6 || [" ", "\t"].contains(line.dropFirst(6).first))
    }

    /// Reads an `assert` line at the margin.
    ///
    /// One space after `none` or `some` opens the period expression, and two
    /// or more open the query, as hledger tells them apart; a `;` after a
    /// space, outside quotes, opens the comment.
    ///
    /// - Throws: `LedgerError.unreadableDirective` for a line hledger
    ///   refuses: one not saying `none` or `some`, or with a period or a
    ///   query it cannot read.
    init(line: String) throws {
        var rest = line.dropFirst("assert".count).drop { $0 == " " || $0 == "\t" }
        let keyword = rest.prefix { $0 != " " && $0 != "\t" }
        guard keyword == "none" || keyword == "some" else {
            throw Self.refusal(line, "assert should be followed by none or some (and the query must match no rows, "
                + "or some rows)")
        }
        expectsRows = keyword == "some"
        rest = Self.withoutComment(rest.dropFirst(keyword.count))
        var queryText = rest
        if rest.first == " " || rest.first == "\t", let start = rest.dropFirst().first, start != " ", start != "\t" {
            let periodText = rest.dropFirst()
            let gap = periodText.range(of: #"[ \t]{2,}"#, options: .regularExpression)
            let written = gap.map { periodText[..<$0.lowerBound] } ?? periodText
            guard let period = PeriodExpression(written.trimmingCharacters(in: .whitespaces)) else {
                throw Self.refusal(line, "could not parse this as a period expression: \(written); one space after "
                    + "none/some begins a period expression, and the query must follow two or more spaces")
            }
            self.period = period
            queryText = gap.map { periodText[$0.upperBound...] } ?? ""
        }
        do {
            query = try Query(parsing: queryText)
        } catch let error as QueryError {
            throw Self.refusal(line, error.message)
        }
    }

    /// Reads the indented line under the rule, which has to be a comment or
    /// `skip DATE-OR-PERIOD`, and adds the period a `skip` line names.
    ///
    /// - Throws: `LedgerError.unreadableDirective` for any other line, a
    ///   `skip` line under a rule with no report interval, and one naming a
    ///   period with an interval or no period at all, as hledger refuses
    ///   each.
    mutating func read(indented line: String) throws {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(";") || trimmed.hasPrefix("#") { return }
        guard trimmed.hasPrefix("skip"), [" ", "\t"].contains(trimmed.dropFirst(4).first) else {
            throw Self.refusal(line, "an indented line after an assert directive should be a skip subdirective, "
                + "like:  skip 2026-05")
        }
        guard period?.interval != nil else {
            throw Self.refusal(line, "skip is only allowed when the assert directive has a period expression with a "
                + "report interval (like daily or monthly)")
        }
        let written = Self.withoutComment(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        guard !written.isEmpty, let skip = PeriodExpression(written), skip.interval == nil else {
            throw Self.refusal(line, "could not parse this as a period (a date, or a period expression without a "
                + "report interval): \(written)")
        }
        skips.append(skip)
    }

    /// The text before the comment, which a `;` opens at the start or after
    /// a space or a tab, outside quotes.
    private static func withoutComment(_ text: Substring) -> Substring {
        var quote: Character?
        var previous: Character = " "
        for index in text.indices {
            let char = text[index]
            if let open = quote {
                if char == open { quote = nil }
            } else if char == "'" || char == "\"" {
                quote = char
            } else if char == ";", previous == " " || previous == "\t" {
                return text[..<index]
            }
            previous = char
        }
        return text
    }

    private static func refusal(_ line: String, _ reason: String) -> LedgerError {
        .unreadableDirective(line, reason: reason)
    }
}
