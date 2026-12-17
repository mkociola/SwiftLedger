// MARK: - `if` rules and `ifs` tables

import Foundation

extension CSVRules {
    /// Reads an `if` rule: matcher lines, the first perhaps on the `if` line
    /// itself, then the indented rules applied when one of them holds.
    ///
    /// Comment lines may stand anywhere in the rule and blank lines among its
    /// rules. A matcher on the `if` line may open with `#` or `;`, which
    /// below it opens a comment unless written `\#` or `\;`.
    mutating func readIf(at start: Int, in lines: [String]) throws -> Int {
        var matchers: [(text: String, line: Int)] = []
        let first = lines[start].dropFirst(2).trimmingCharacters(in: .whitespaces)
        if !first.isEmpty { matchers.append((first, start + 1)) }
        var index = start + 1
        while index < lines.count, !Self.isIndented(lines[index]) {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, !Self.isComment(trimmed) {
                let text = trimmed.hasPrefix("\\#") || trimmed.hasPrefix("\\;") ? String(trimmed.dropFirst()) : trimmed
                matchers.append((text, index + 1))
            }
            index += 1
        }
        var rule = Conditional()
        for matcher in matchers {
            let read = try CSVMatcher.line(matcher.text, line: matcher.line)
            if read.andsAbove, !rule.condition.isEmpty {
                rule.condition[rule.condition.count - 1] += read.terms
            } else {
                rule.condition.append(read.terms)
            }
        }
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, !Self.isComment(trimmed) {
                guard Self.isIndented(lines[index]) else { break }
                try rule.read(trimmed, line: index + 1)
            }
            index += 1
        }
        guard !rule.condition.isEmpty, !rule.isEmpty else {
            throw LedgerError.parseError(
                line: start + 1,
                message: "start of if rule found, but no assignment rules afterward "
                    + "(assignment rules in an if rule should be indented)",
            )
        }
        conditionals.append(rule)
        return index
    }

    /// Reads an `ifs` table, or the older `if` form with the delimiter
    /// straight after the word: a header line naming the fields, then one
    /// row per matcher, up to a blank line. Each row is an `if` rule of its
    /// own, assigning the values it does not leave blank.
    mutating func readTable(at start: Int, in lines: [String]) throws -> Int {
        let header = lines[start].hasPrefix("ifs") ? lines[start].dropFirst(3) : lines[start].dropFirst(2)
        let body = header.drop { $0 == " " || $0 == "\t" }
        guard let delimiter = body.first, delimiter.isPunctuation || delimiter.isSymbol else {
            throw LedgerError.parseError(line: start + 1, message: "an ifs table needs a delimiter before its fields")
        }
        let fields = Self.cells(of: body.dropFirst(), by: delimiter)
        for field in fields where !Self.isHledgerField(field, allowingInOut: true) && !Self.actions.contains(field) {
            throw LedgerError.parseError(line: start + 1, message: "\(field) is no hledger field an ifs table can set")
        }
        var index = start + 1
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { break }
            index += 1
            if Self.isComment(trimmed) { continue }
            let cells = Self.cells(of: lines[index - 1][...], by: delimiter)
            guard cells.count == fields.count + 1 else {
                throw LedgerError.parseError(
                    line: index,
                    message: "this row has \(cells.count - 1) values where the table names \(fields.count) fields: "
                        + "the delimiter must appear the same number of times in each line",
                )
            }
            var rule = try Conditional(condition: [CSVMatcher.line(cells[0], line: index).terms])
            for (field, value) in zip(fields, cells.dropFirst()) where !value.isEmpty {
                try rule.read(field + " " + value, line: index)
            }
            conditionals.append(rule)
        }
        return index
    }

    private static let actions: Set<String> = ["skip", "end", "merge"]

    /// `text` split at each `delimiter` outside a `%{...}` expression, each
    /// part trimmed.
    private static func cells(of text: Substring, by delimiter: Character) -> [String] {
        var cells = [""]
        var depth = 0
        var previous: Character?
        for character in text {
            if character == "{", previous == "%" { depth += 1 }
            if character == "}", depth > 0 { depth -= 1 }
            if character == delimiter, depth == 0 { cells.append("") } else { cells[cells.count - 1].append(character) }
            previous = character
        }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isIndented(_ line: String) -> Bool {
        line.first == " " || line.first == "\t"
    }

    private static func isComment(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("#") || trimmed.hasPrefix(";")
    }
}

extension CSVRules.Conditional {
    /// Reads one rule of an `if` rule's body: `skip [N]`, `end`, `merge [N]`
    /// or a field assignment. In an `ifs` table a `skip`, `end` or `merge`
    /// cell holds the number alone.
    mutating func read(_ rule: String, line: Int) throws {
        let word = String(rule.prefix { !$0.isWhitespace })
        let argument = rule.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
        switch word {
        case "skip": skip = try CSVRules.count(argument, of: word, line: line)
        case "merge": merge = try CSVRules.count(argument, of: word, line: line)
        case "end": end = true
        default:
            guard let assignment = try CSVRules.assignment(rule, line: line) else {
                throw CSVRules.unexpected(rule, at: line)
            }
            assignments.append(assignment)
        }
    }
}
