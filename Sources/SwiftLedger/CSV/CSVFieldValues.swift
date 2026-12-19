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

    /// The values worked out so far, by field and assignment, so that each
    /// assignment is worked out once for the record. Without it a field
    /// whose every assignment names the one before it twice, `comment
    /// %{comment}%{comment}`, doubles the work with each line, and sixty
    /// such lines never finish. A class, so that reading a value need not
    /// be a mutation.
    private final class Cache {
        var values: [String: String] = [:]
    }

    /// The longest value a rule may put together. A rule that doubles a
    /// value sixty times over would otherwise ask for more memory than
    /// there is, in hledger as much as here.
    private static let lengthLimit = 1_000_000

    let record: CSVRecordGroup
    private var candidates: [String: [Candidate]] = [:]
    private let cache = Cache()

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
    ///   value depends on itself through `%{...}`, or grows past a million
    ///   characters.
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
        if let known = cache.values[key] { return known }
        guard !visiting.contains(key) else {
            throw LedgerError.parseError(
                line: candidate.assignment.line, message: "the value of \(field) depends on itself",
            )
        }
        let visiting = visiting.union([key])
        let value = try Self.bounded(candidate.assignment.value.evaluate { expression in
            try evaluate(expression, in: field, before: count - 1, candidate, visiting)
        }, line: candidate.assignment.line).trimmingCharacters(in: .whitespacesAndNewlines)
        cache.values[key] = value
        return value
    }

    private static func bounded(_ value: String, line: Int) throws -> String {
        guard value.utf8.count <= lengthLimit else {
            throw LedgerError.parseError(line: line, message: "the rules make a value of over a million characters")
        }
        return value
    }

    private func evaluate(
        _ expression: CSVExpression, in field: String, before count: Int, _ candidate: Candidate,
        _ visiting: Set<String>,
    ) throws -> String {
        // Only the whole value is trimmed (`value(_:upTo:visiting:)`): a
        // function's arguments keep their spaces, as hledger keeps them, so
        // `replace(%desc, " *ref#[0-9]+", "")` takes the space before `ref`.
        switch expression {
        case let .literal(text): text
        case let .number(number): String(number)
        case let .csvField(name): record.field(name)
        case let .group(number):
            candidate.groups.indices.contains(number - 1) ? candidate.groups[number - 1] : ""
        case let .hledgerField(name):
            try value(name, upTo: name == field ? count : candidates[name]?.count ?? 0, visiting: visiting) ?? ""
        case let .call(function, arguments):
            try Self.bounded(function.apply(arguments.map {
                try evaluate($0, in: field, before: count, candidate, visiting)
            }), line: candidate.assignment.line)
        }
    }
}
