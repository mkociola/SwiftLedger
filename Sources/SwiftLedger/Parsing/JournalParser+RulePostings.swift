// MARK: - The postings of periodic and automated rules

import Foundation

extension JournalParser {
    /// Refuses a periodic rule's header, `~ PERIOD  DESCRIPTION`, whose
    /// period expression hledger 2.0 cannot read. The expression runs to a
    /// comment or to two spaces or tabs, which open the description, so
    /// `~ every 5th day YouTube Premium` is refused as hledger refuses it:
    /// the rule is kept as written and generates nothing, and a header
    /// hledger stops at is a typo the file would otherwise carry unseen.
    static func requirePeriodicHeader(_ line: String, lineNumber: Int) throws {
        let header = line.dropFirst().drop { $0 == " " || $0 == "\t" }.prefix { $0 != ";" }
        let gap = header.range(of: #"[ \t]{2,}"#, options: .regularExpression)
        let period = (gap.map { header[..<$0.lowerBound] } ?? header).trimmingCharacters(in: .whitespaces)
        guard period.isEmpty || PeriodExpression(period) == nil else { return }
        throw LedgerError.parseError(
            line: lineNumber,
            message: "could not parse this as a period expression: \(period); the description, if any, "
                + "must follow two or more spaces",
        )
    }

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
    ///
    /// The dates its comment writes have to be ones the calendar has, and
    /// under an automated rule full ones (`requireDates(in:isAutomated:)`).
    ///
    /// Returns the account the line posts to, booked under the `alias` and
    /// `apply account` lines in force, or `nil` for a blank or comment line.
    @discardableResult
    func requireRulePosting(
        _ line: String, lineNumber: Int, isAutomated: Bool, style: JournalStyleCollector,
    ) throws -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isFullLineComment(trimmed) else { return nil }
        var copy = style
        var posting = line
        if isAutomated, let multiplier = multiplier(in: trimmed) {
            if !multiplier.isEmpty {
                let (field, _) = try readAnnotation(multiplier, year: nil, lineNumber: lineNumber, in: &copy)
                // A bare `*` before a balance assertion, `*=1` or `* = 1`,
                // is zero.
                let isBare = field.amount.isEmpty && field.price == nil && field.assertion != nil
                guard isBare || multiplier.first?.isWhitespace != true && !field.amount.isEmpty else {
                    throw LedgerError.unreadableAmount(multiplier, reason: "a multiplier is a number straight after *")
                }
                if !isBare { _ = try parseShapedAmount(field.amount, lineNumber: lineNumber, in: copy) }
            }
            // Only the amount's `*` goes: a status mark or a name may hold one.
            let account = splitAccountAndAmount(trimmed).0
            let start = trimmed.range(of: account)?.upperBound ?? trimmed.startIndex
            if let star = trimmed.range(of: "*" + multiplier, range: start ..< trimmed.endIndex) {
                posting = trimmed.replacingCharacters(in: star, with: multiplier)
            }
        }
        let raw = try parsePosting(posting, lineNumber: lineNumber, into: &copy)
        try Self.requireDates(in: raw.comment.map { [$0[...]] } ?? [], isAutomated: isAutomated)
        return try raw.booked(by: copy.accountNames).accountName
    }

    /// Refuses a `;` comment line under a rule's posting whose dates hledger
    /// 2.0 refuses (`requireDates(in:isAutomated:)`). One above every posting is the
    /// rule's own, and dates nothing. The error is located at the line.
    func requireRulePostingComment(at index: Int, in lines: [String], scan: inout BlockScan) throws {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(";"), let owner = indentedLineOwner(at: index, in: lines, scan: &scan),
              owner.keyword == "~" || owner.keyword == "=",
              let above = lines[..<index].last(where: { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(";") }),
              above.first == " " || above.first == "\t"
        else { return }
        try located(line: index + 1, entry: nil) {
            try Self.requireDates(in: [trimmed.dropFirst()], isAutomated: owner.keyword == "=")
        }
    }

    /// Refuses the comment `lines` of a rule's posting when a date they
    /// write cannot be read, or, under an automated rule, leaves out its
    /// year: that rule has no date of its own to take one from, and hledger
    /// 2.0 refuses `date:01-05` there whatever `Y` line is in force. Under a
    /// periodic rule it reads `date:01-05`, so there the date is read in a
    /// leap year, which has every day a yearless date can name.
    private static func requireDates(in lines: [Substring], isAutomated: Bool) throws {
        guard isAutomated else {
            _ = try Posting.writtenDates(in: lines, year: 2000)
            return
        }
        let dates = try [2001, 2002].map { try Posting.writtenDates(in: lines, year: $0) }
        guard dates[0].date == dates[1].date, dates[0].date2 == dates[1].date2 else {
            throw LedgerError.invalidDate("a rule's posting date needs its year")
        }
    }

    /// Refuses a balance assignment to an account an automated rule posts
    /// to, anywhere in the file tree, as hledger 2.0 refuses one with or
    /// without `--auto`: the rule's posting would change the balance the
    /// assignment is computed from, so the entry could not be balanced.
    static func requireNoAssignmentToRuleAccount(_ entry: RawEntry, ruleAccounts: Set<String>) throws {
        let assigned = entry.rawPostings.filter(isAssignment)
        guard let posting = assigned.first(where: { ruleAccounts.contains($0.accountName) }) else { return }
        throw LedgerError.parseError(
            line: posting.lineNumber,
            message: "Balance assignments may not be used on accounts affected by auto posting rules: "
                + posting.accountName,
        )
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

extension JournalParser {
    /// How far a file's lines have been read for the block an indented line
    /// belongs to, and what was found: the last line at the margin with no
    /// empty line after it, and whether a line of nothing but spaces
    /// follows it.
    ///
    /// Each indented line outside a dated entry asks for its block, and
    /// walking up to the block's opening line for every one of them took a
    /// time that grew with the square of the block's length. Carried
    /// forward, each line is passed once. It belongs to one file's lines:
    /// the collector an included file starts from has a new one.
    struct BlockScan {
        var read = 0
        var margin: String?
        var crossedWhitespaceLine = false
    }

    /// `indentedLineOwner(at:in:)`, reading on from where `scan` stopped
    /// rather than back up from `index`.
    func indentedLineOwner(
        at index: Int, in lines: [String], scan: inout BlockScan,
    ) -> (keyword: String, line: String)? {
        if scan.read > index { scan = BlockScan() }
        for line in lines[scan.read ..< index] {
            if line.isEmpty {
                scan.margin = nil
            } else if !line.isIndentedLine {
                (scan.margin, scan.crossedWhitespaceLine) = (line, false)
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                scan.crossedWhitespaceLine = true
            }
        }
        scan.read = index
        guard let margin = scan.margin else { return nil }
        let keyword = blockKeyword(of: margin, acrossWhitespaceLine: scan.crossedWhitespaceLine)
        return keyword.map { ($0, Self.directive(margin)) }
    }
}
