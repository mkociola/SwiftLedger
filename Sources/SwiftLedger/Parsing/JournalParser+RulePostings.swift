// MARK: - The postings of periodic and automated rules

import Foundation

extension JournalParser {
    /// Refuses a posting line under a periodic (`~`) or automated (`=`) rule
    /// that hledger 2.0 refuses: one whose amount, cost or balance assertion
    /// it cannot read, `5 X / 0` or `1..5` say, read as a dated entry's
    /// posting is read.
    ///
    /// The rule is kept as written and generates nothing, but a line hledger
    /// stops at is a typo that changed what the file says. The posting is
    /// read against a copy of the style, so that a rule teaches the file's
    /// commodities nothing. Under an automated rule an amount `*N` multiplies
    /// the matched posting's amount by N, which hledger reads as an amount
    /// alone, never an expression, written straight after the `*`: `*2 + 3`,
    /// `*(2)` and `* 2` are refused, and a bare `*` is zero.
    func requireRulePosting(
        _ line: String, lineNumber: Int, isAutomated: Bool, style: JournalStyleCollector,
    ) throws {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isFullLineComment(trimmed) else { return }
        var copy = style
        var posting = line
        if isAutomated, let multiplier = multiplier(in: trimmed) {
            if !multiplier.isEmpty {
                let (field, _) = try readAnnotation(multiplier, year: nil, lineNumber: lineNumber, in: &copy)
                guard multiplier.first?.isWhitespace != true, !field.amount.isEmpty else {
                    throw LedgerError.unreadableAmount(multiplier, reason: "a multiplier is a number straight after *")
                }
                _ = try parseShapedAmount(field.amount, lineNumber: lineNumber, in: copy)
            }
            posting = trimmed.replacingOccurrences(of: "*" + multiplier, with: multiplier)
        }
        _ = try parsePosting(posting, lineNumber: lineNumber, into: &copy)
    }

    /// What follows the `*` opening a posting's amount, its comment left
    /// off, or `nil` when the amount opens with no `*`.
    private func multiplier(in line: String) -> String? {
        var rest = line
        if rest.first.flatMap({ ClearingStatus(rawValue: String($0)) }) != nil {
            rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        let (_, field) = splitAccountAndAmount(rest)
        guard let amount = splitPostingComment(field).0, amount.first == "*" else { return nil }
        return String(amount.dropFirst())
    }
}
