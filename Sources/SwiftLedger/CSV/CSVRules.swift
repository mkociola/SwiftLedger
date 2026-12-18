// MARK: - CSV rules files

import Foundation

/// What a CSV rules file declares, read as hledger 2.0 reads it.
///
/// A rules file says how to read CSV data (its separator, encoding, header
/// lines, date format, decimal mark and record order) and how to make a
/// transaction of each record: which hledger field takes which value, at the
/// top level or in an `if` rule that holds for the record. `include` lines
/// are read in place, depth first, so a rule written after one overrides the
/// same rule in the included file. A rule written twice counts once: the
/// last one, except `skip`, where the first counts, and `source`, which may
/// be written once only.
///
/// Nothing in a rules file is ever run. hledger can read data from a shell
/// command named by `source`, and archive data files on import; SwiftLedger
/// refuses a rules file that names a command, and never moves, archives or
/// writes a file.
struct CSVRules {
    /// A value a rule gives a hledger field, and the line that gives it.
    struct Assignment {
        var field: String
        var value: CSVTemplate
        var line: Int
    }

    /// An `if` rule, or one row of an `ifs` table: its condition, and what
    /// it does when the condition holds.
    struct Conditional {
        /// Alternatives, each a list of terms that must all hold.
        var condition: [[CSVMatcher]] = []
        var assignments: [Assignment] = []
        var skip: Int?
        var end = false
        var merge: Int?

        var isEmpty: Bool {
            assignments.isEmpty && skip == nil && !end && merge == nil
        }

        /// Whether the condition holds for `record`, with the match groups
        /// of the alternative that held, for `\N` in its assignments.
        func groups(matching record: CSVRecordGroup) -> [String]? {
            for alternative in condition {
                let results = alternative.map { $0.match(record) }
                if results.allSatisfy(\.holds) { return results.flatMap(\.groups) }
            }
            return nil
        }
    }

    var file: URL
    /// The `source` rule's pattern and line.
    var source: (pattern: String, line: Int)?
    var separator: Character?
    var encoding: String.Encoding?
    var skip: Int?
    var dateFormat: String?
    var timeZone: TimeZone?
    var decimalMark: Character?
    var newestFirst = false
    var intraDayReversed = false
    var balanceType = BalanceAssertionOperator.single
    /// The last `fields` list's names, lower-cased, with each name's first
    /// position, for `%NAME`.
    var fieldNames: [String: Int] = [:]
    /// Top-level assignments, a `fields` list's among them, in the order
    /// written.
    var assignments: [Assignment] = []
    var conditionals: [Conditional] = []
    /// A top-level `merge`, which joins every record with the ones after it.
    var merge: Int?
    /// A top-level `end`, which reads no record at all.
    var end = false

    /// Whether `name` is a hledger field a rule can assign: `date`, `date2`,
    /// `status`, `code`, `description`, `comment`, `currency`, `balance` and
    /// `amount`, `amount-in`, `amount-out`, the numbered forms of these from
    /// 1 to 99, and `accountN`, which has only the numbered one.
    static func isHledgerField(_ name: String, allowingInOut: Bool = false) -> Bool {
        var stem = Substring(name)
        if allowingInOut, let dash = stem.lastIndex(of: "-"), ["-in", "-out"].contains(stem[dash...]) {
            guard stem.hasPrefix("amount") else { return false }
            stem = stem[..<dash]
        }
        if ["date", "date2", "status", "code", "description"].contains(stem) { return true }
        let base = stem.prefix { !$0.isASCIIDigit }
        let number = stem.dropFirst(base.count)
        guard number.isEmpty || number.first != "0" && number.count <= 2 && number.allSatisfy(\.isASCIIDigit) else {
            return false
        }
        if base == "account" { return !number.isEmpty }
        return ["comment", "currency", "balance", "amount"].contains(base)
    }

    // MARK: - Reading

    /// Reads the rules file at `file` and the files its `include` lines
    /// name, through `read`.
    ///
    /// - Throws: `LedgerError.inIncludedFile` naming the rules file, around
    ///   a `LedgerError.parseError` at the line hledger refuses it at.
    static func read(_ file: URL, reading read: (URL) throws -> Data) throws -> CSVRules {
        var rules = CSVRules(file: file)
        try rules.read(file, reading: read, chain: [])
        return rules
    }

    private mutating func read(_ file: URL, reading read: (URL) throws -> Data, chain: [URL]) throws {
        do {
            let text = try JournalParser.utf8Text(read(file), of: file)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
            }
            var index = 0
            while index < lines.count {
                guard lines[index].hasPrefix("include"), lines[index].dropFirst(7).first?.isWhitespace ?? true else {
                    index = try readRule(at: index, in: lines)
                    continue
                }
                index += 1
                let path = Self.expandingHome(lines[index - 1].dropFirst(7).trimmingCharacters(in: .whitespaces))
                let included = URL(fileURLWithPath: path, relativeTo: file.deletingLastPathComponent())
                    .standardizedFileURL
                guard !(chain + [file]).contains(included) else {
                    throw LedgerError.parseError(line: index, message: "This included file forms a cycle: \(path)")
                }
                do { try self.read(included, reading: read, chain: chain + [file]) } catch let error as LedgerError {
                    throw LedgerError.inJournal(line: index, entry: nil, underlying: error)
                }
            }
        } catch let error as LedgerError {
            throw LedgerError.inIncludedFile(file.path, underlying: error)
        } catch {
            throw LedgerError.unreadableInclude(file.path, reason: error.localizedDescription)
        }
    }

    static func expandingHome(_ path: some StringProtocol) -> String {
        path == "~" || path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : String(path)
    }

    /// Reads the rule starting at `index` and returns the index of the line
    /// after it. A blank line or a comment line reads as nothing; `*` no
    /// longer opens a comment in hledger 2.0.
    private mutating func readRule(at index: Int, in lines: [String]) throws -> Int {
        let line = lines[index]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(";") { return index + 1 }
        let word = String(line.prefix { !$0.isWhitespace })
        let argument = line.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
        if line.first == " " || line.first == "\t" {
            throw Self.unexpected(line, at: index + 1)
        } else if word == "if" {
            return try readIf(at: index, in: lines)
        } else if word == "ifs" || ["if", "ifs"].contains(where: { opening in
            word.hasPrefix(opening)
                && word.dropFirst(opening.count).first.map { $0.isPunctuation || $0.isSymbol } == true
        }) {
            return try readTable(at: index, in: lines)
        } else if word == "fields" {
            try readFields(argument, line: index + 1)
        } else if try !readDirective(word, argument, line: index + 1) {
            guard let assignment = try Self.assignment(line, line: index + 1) else {
                throw Self.unexpected(line, at: index + 1)
            }
            assignments.append(assignment)
        }
        return index + 1
    }

    /// `HLEDGERFIELD VALUE`, the field name ended by a space, a tab or `:`,
    /// or `nil` when the line opens with no hledger field name.
    static func assignment(_ line: String, line number: Int) throws -> Assignment? {
        let name = String(line.prefix { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") })
        let rest = line.dropFirst(name.count)
        guard isHledgerField(name, allowingInOut: true), rest.first.map({ $0 == ":" || $0.isWhitespace }) ?? true
        else { return nil }
        let value = rest.drop { $0 == ":" || $0 == " " || $0 == "\t" }
        return try Assignment(field: name, value: CSVTemplate(String(value), line: number), line: number)
    }

    /// `fields NAME, NAME, ...`: names the CSV columns, and assigns each one
    /// named like a hledger field to that field. A name may be quoted to hold
    /// spaces, and a comma inside the quotes is part of the name, as hledger
    /// 2.0 reads it; names are compared in lower case.
    private mutating func readFields(_ list: String, line: Int) throws {
        var cells = [""]
        var isQuoted = false
        for char in list {
            if char == "\"" { isQuoted.toggle() }
            if char == ",", !isQuoted { cells.append("") } else { cells[cells.count - 1].append(char) }
        }
        cells = cells.map { $0.trimmingCharacters(in: .whitespaces) }
        guard cells.count >= 2 else {
            let message = "a fields list needs at least two names, separated by ','"
            throw LedgerError.parseError(line: line, message: message)
        }
        var names: [String: Int] = [:]
        for (position, cell) in cells.enumerated() {
            let quoted = cell.count >= 2 && cell.hasPrefix("\"") && cell.hasSuffix("\"")
            let name = (quoted ? String(cell.dropFirst().dropLast()) : cell).lowercased()
            guard quoted || !name.contains(where: \.isWhitespace) else {
                throw LedgerError.parseError(line: line, message: "a field name may not hold a space: \(cell)")
            }
            guard !name.isEmpty, names[name] == nil else { continue }
            names[name] = position
            if Self.isHledgerField(name, allowingInOut: true) {
                assignments.append(Assignment(field: name, value: CSVTemplate(field: position + 1), line: line))
            }
        }
        fieldNames = names
    }

    static func unexpected(_ line: String, at number: Int) -> LedgerError {
        LedgerError.parseError(
            line: number,
            message: "\(line) is no rule: expecting a blank or comment line, a directive, a field assignment, "
                + "a field name list, an if rule or an ifs table",
        )
    }
}
