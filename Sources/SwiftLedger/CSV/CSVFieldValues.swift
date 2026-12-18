// MARK: - The value each hledger field takes for a record

import Foundation

/// The values a rules file gives the hledger fields for one record, worked
/// out as hledger 2.0 works them out.
///
/// A field's assignments are taken in hledger's order: the top-level ones,
/// those a `fields` list makes included, in the order written, then those of
/// each `if` rule holding for the record, in the order written. The last one
/// is the field's value. Within it, `%{FIELD}` naming the same field is the
/// value of the assignment before it, which is how a rule adds to a comment,
/// and naming another field is that field's final value. A value is text as
/// the rules make it, before anything reads it as a date or an amount, and is
/// stripped of outer whitespace.
struct CSVFieldValues {
    private struct Candidate {
        var assignment: CSVRules.Assignment
        /// The match groups of the `if` rule the assignment is in.
        var groups: [String]
    }

    let record: CSVRecordGroup
    private var candidates: [String: [Candidate]] = [:]

    init(rules: CSVRules, record: CSVRecordGroup) {
        self.record = record
        for assignment in rules.assignments {
            candidates[assignment.field, default: []].append(Candidate(assignment: assignment, groups: []))
        }
        for rule in rules.conditionals {
            guard let groups = rule.groups(matching: record) else { continue }
            for assignment in rule.assignments {
                candidates[assignment.field, default: []].append(Candidate(assignment: assignment, groups: groups))
            }
        }
    }

    /// Every hledger field some rule assigns for this record.
    var assignedFields: [String] {
        Array(candidates.keys)
    }

    /// The field's value, or `nil` when no rule assigns it.
    ///
    /// - Throws: `LedgerError.parseError` at the assignment's line when its
    ///   value depends on itself through `%{...}`.
    func value(_ field: String) throws -> String? {
        try value(field, upTo: candidates[field]?.count ?? 0, visiting: [])
    }

    /// The field's value when it is not empty.
    func nonEmpty(_ field: String) throws -> String? {
        try value(field).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func value(_ field: String, upTo count: Int, visiting: Set<String>) throws -> String? {
        guard count > 0, let candidate = candidates[field]?[count - 1] else { return nil }
        let key = "\(field) \(count)"
        guard !visiting.contains(key) else {
            throw LedgerError.parseError(
                line: candidate.assignment.line, message: "the value of \(field) depends on itself",
            )
        }
        let visiting = visiting.union([key])
        return try candidate.assignment.value.evaluate { expression in
            try evaluate(expression, in: field, before: count - 1, groups: candidate.groups, visiting: visiting)
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func evaluate(
        _ expression: CSVExpression, in field: String, before count: Int, groups: [String], visiting: Set<String>,
    ) throws -> String {
        // Only the whole value is trimmed (`value(_:upTo:visiting:)`): a
        // function's arguments keep their spaces, as hledger keeps them, so
        // `replace(%desc, " *ref#[0-9]+", "")` takes the space before `ref`.
        switch expression {
        case let .literal(text): text
        case let .number(number): String(number)
        case let .csvField(name): record.field(name)
        case let .group(number): groups.indices.contains(number - 1) ? groups[number - 1] : ""
        case let .hledgerField(name):
            try value(name, upTo: name == field ? count : candidates[name]?.count ?? 0, visiting: visiting) ?? ""
        case let .call(function, arguments):
            try function.apply(arguments.map {
                try evaluate($0, in: field, before: count, groups: groups, visiting: visiting)
            })
        }
    }
}
