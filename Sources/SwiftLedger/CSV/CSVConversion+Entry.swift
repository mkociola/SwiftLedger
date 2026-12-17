// MARK: - One record's entry

import Foundation

extension CSVConversion {
    /// The entry `record` generates: its header from the `date`, `date2`,
    /// `status`, `code`, `description` and `comment` fields, and a posting
    /// for each number from 1 to 99 that some rule gives an account, an
    /// amount or a balance.
    func entry(of record: CSVRecordGroup) throws -> JournalParser.RawEntry {
        let values = CSVFieldValues(rules: rules, record: record)
        let date = try date(values.value("date") ?? "")
        let header = try JournalParser.ParsedHeader(
            date: date,
            auxDate: values.nonEmpty("date2").map(self.date),
            status: Self.status(values.value("status") ?? ""),
            code: values.nonEmpty("code")?.replacingOccurrences(of: ")", with: "]"),
            description: Self.description(values.value("description") ?? ""),
            comment: values.nonEmpty("comment").map(Self.unescaped),
        )
        let numbers = Set(values.assignedFields.flatMap(Self.postingNumbers)).sorted()
        let postings = try numbers.compactMap { try posting($0, values, line: record.rows[0].line) }
        let entry = JournalParser.RawEntry(
            header: header, rawPostings: postings, leadingComments: [], source: nil,
            lineNumber: record.rows[0].line, headerLine: record.wholeRecord,
        )
        for raw in postings {
            try parser.requireUndatedAssignment(raw, year: date.year, entry: record.wholeRecord)
        }
        return entry
    }

    private func date(_ text: String) throws -> JournalDate {
        try CSVDate.read(text, format: rules.dateFormat, timeZone: rules.timeZone)
    }

    /// The postings a field can make: its number, and for the unnumbered
    /// amount fields the first two, `balance` being the first's.
    private static func postingNumbers(_ field: String) -> [Int] {
        let stem = field.hasSuffix("-in") ? field.dropLast(3) : field.hasSuffix("-out") ? field.dropLast(4) : field[...]
        let base = stem.prefix { !$0.isASCIIDigit }
        if let number = Int(stem.dropFirst(base.count)) {
            return ["account", "amount", "balance", "comment", "currency"].contains(base) ? [number] : []
        }
        return base == "amount" ? [1, 2] : base == "balance" ? [1] : []
    }

    private static func status(_ value: String) throws -> ClearingStatus {
        switch value {
        case "": return .unmarked
        case "*": return .cleared
        case "!": return .pending
        default:
            let message = "could not parse status value \"\(value)\" (should be *, ! or empty)"
            throw LedgerError.parseError(line: 0, message: message)
        }
    }

    /// A journal reads a description up to its first `;`, so hledger writes
    /// that as `.,`, and a line break as a space.
    private static func description(_ value: String) -> String {
        value.replacingOccurrences(of: ";", with: ".,")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    /// A comment with each `\n` it writes as a line break.
    private static func unescaped(_ value: String) -> String {
        value.replacingOccurrences(of: "\\n", with: "\n")
    }

    /// Posting `number`, or `nil` when no rule gives it an account, an
    /// amount or a balance. An amount with no account goes to
    /// `income:unknown` when it is negative and to `expenses:unknown`
    /// otherwise, and a balance alone to `expenses:unknown`, as hledger
    /// names them.
    private func posting(_ number: Int, _ values: CSVFieldValues, line: Int) throws -> JournalParser.RawPosting? {
        let account = try values.nonEmpty("account\(number)")
        let amount = try amount(of: number, values)
        let balance = try values.nonEmpty("balance\(number)") ?? (number == 1 ? values.nonEmpty("balance") : nil)
        guard account != nil || amount != nil || balance != nil else { return nil }
        let currency = try values.nonEmpty("currency\(number)") ?? values.nonEmpty("currency")
        var posted = try amount.map { try parsed($0.text, currency: currency) }
        if amount?.unnumbered == true, number == 2 { posted = posted?.negatedAtCost }
        let name = account ?? (posted.map { $0.amount.quantity < 0 } == true ? "income:unknown" : "expenses:unknown")
        let (accountName, kind) = Posting.Kind.split(name)
        let asserted = try balance.map { try parsed($0, currency: currency).amount }
        return try JournalParser.RawPosting(
            accountName: accountName,
            kind: kind,
            amount: posted?.amount,
            price: posted?.price,
            balanceAssertion: asserted,
            balanceAssertionOperator: rules.balanceType,
            comment: values.nonEmpty("comment\(number)").map(Self.unescaped),
            written: posted?.written ?? WrittenDigits(),
            lineNumber: line,
        ).booked(by: aliases)
    }
}
