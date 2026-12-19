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
        let postings = try JournalParser.roundingCalculated(
            numbers.compactMap { try posting($0, values, line: record.rows[0].line) },
        )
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
        guard let status = ClearingStatus(rawValue: value) else {
            let message = "could not parse status value \"\(value)\" (should be *, ! or empty)"
            throw LedgerError.parseError(line: 0, message: message)
        }
        return status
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
    ///
    /// A numbered field a rule assigns counts even when its value comes out
    /// empty, as hledger 2.0 counts it: an empty `accountN` drops the
    /// posting, so a record whose account field is blank leaves its entry
    /// unbalanced rather than booked to an unknown account, and an empty
    /// `balanceN` or `currencyN` stands in for the unnumbered field.
    private func posting(_ number: Int, _ values: CSVFieldValues, line: Int) throws -> JournalParser.RawPosting? {
        let account = try values.value("account\(number)")
        if account?.isEmpty == true { return nil }
        var amount = try amount(of: number, values)
        // The unnumbered amount goes to posting 1 alone when that one is a
        // `(virtual)` posting, which needs no counterpart: posting 2, if a
        // rule names its account, is left for the entry to balance, as
        // hledger 2.0 generates it.
        let firstIsVirtual = try values.value("account1").map { Posting.Kind.split($0).1 == .virtual } == true
        if number == 2, amount?.unnumbered == true, firstIsVirtual { amount = nil }
        let balance = try (values.value("balance\(number)") ?? (number == 1 ? values.value("balance") : nil))
            .flatMap { $0.isEmpty ? nil : $0 }
        guard account != nil || amount != nil || balance != nil else { return nil }
        let currency = try (values.value("currency\(number)") ?? values.value("currency"))
            .flatMap { $0.isEmpty ? nil : $0 }
        var posted = try amount.map { try parsed($0.text, currency: currency) }
        if amount?.unnumbered == true, number == 2 { posted = posted?.negatedAtCost }
        let name = account ?? (posted.map { $0.amount.quantity < 0 } == true ? "income:unknown" : "expenses:unknown")
        // A run of two spaces would end the name on a journal line, and
        // hledger refuses the record over it.
        if ["  ", " \t", "\t ", "\t\t"].contains(where: name.contains) {
            throw LedgerError.parseError(
                line: 0, message: "could not use \"\(name)\" as the account name for posting \(number)",
            )
        }
        let (accountName, kind) = Posting.Kind.split(name)
        let asserted = try balance.map { try parsed($0, currency: currency, isBalance: true) }
        // A balance assignment's places count toward those an amount
        // expression in the entry rounds to, as they count in a journal.
        var written = posted?.written ?? WrittenDigits()
        written.assertion = asserted?.written.amount
        return try JournalParser.RawPosting(
            accountName: accountName,
            kind: kind,
            amount: posted?.amount,
            price: posted?.price,
            costBasis: posted.flatMap { posted in posted.annotation?.costBasis(of: posted.amount) },
            balanceAssertion: asserted?.amount,
            balanceAssertionOperator: rules.balanceType,
            comment: values.nonEmpty("comment\(number)").map(Self.unescaped),
            written: written,
            lineNumber: line,
        ).booked(by: aliases)
    }
}
