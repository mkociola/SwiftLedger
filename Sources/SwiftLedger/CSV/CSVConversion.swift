// MARK: - Turning CSV records into entries

import Foundation

/// Makes the entries hledger 2.0 generates from CSV records under a rules
/// file, in the order hledger puts them.
///
/// Each record is taken in file order. A `skip` or `end` in the first `if`
/// rule holding for it that has one drops it, or it and every record after
/// it; a `merge`, top level or in an `if` rule holding for it, joins the next
/// records onto it, passing over the ones a `skip` drops. What is left has to
/// have two fields at least, and becomes one entry, built from the values
/// the rules give the hledger fields (`CSVFieldValues`).
///
/// The entries are built from the fields directly, never written out as
/// journal text and read back, so a description holding `;` or a code
/// holding `)` cannot be read as other syntax; hledger replaces those two
/// characters, and so does this. Amounts are read by the parser's own
/// amount functions, under no directive of the including journal: hledger
/// reads CSV data by its rules alone, so `D`, `decimal-mark`, `Y` and `apply
/// account` lines do not reach it, while the `alias` lines in force at the
/// `include` line do.
struct CSVConversion {
    let rules: CSVRules
    let parser: JournalParser
    /// The style amounts are read in: the rules' `decimal-mark` and nothing
    /// else.
    let style: JournalStyleCollector
    /// The account aliases in force at the `include` line, with no `apply
    /// account` parent.
    let aliases: AccountNameRewrites

    init(rules: CSVRules, parser: JournalParser, aliases: AccountNameRewrites) {
        self.rules = rules
        self.parser = parser
        var style = JournalStyleCollector()
        if let mark = rules.decimalMark { style.declareDecimalMark(mark) }
        self.style = style
        self.aliases = AccountNameRewrites(aliases: aliases.aliases)
    }

    /// The entries `records` generate, ordered as hledger orders them.
    ///
    /// - Throws: The first error converting a record, located at its line
    ///   in the CSV file with the record as the entry.
    func entries(of records: [CSVRecord]) throws -> [JournalParser.RawEntry] {
        guard !rules.end else { return [] }
        var entries: [JournalParser.RawEntry] = []
        var index = 0
        while index < records.count {
            if let count = skipped(records[index]) {
                index += min(count, records.count - index)
                continue
            }
            var rows = [records[index]]
            index += 1
            let joining = merge(for: group(rows))
            while rows.count <= joining, index < records.count {
                if let count = skipped(records[index]) {
                    index += min(count, records.count - index)
                } else {
                    rows.append(records[index])
                    index += 1
                }
            }
            let record = group(rows)
            do {
                guard rows[0].fields.count >= 2 else {
                    throw LedgerError.parseError(
                        line: 0, message: "This CSV record has less than two fields. Perhaps the separator is wrong "
                            + "(it can be set with a separator rule).",
                    )
                }
                try entries.append(entry(of: record))
            } catch let error as LedgerError {
                throw Self.located(error, at: record)
            }
        }
        return ordered(entries)
    }

    /// `error` located at the record's first line in the CSV file, with the
    /// record as the entry. A rule's error found while converting a record is
    /// the record's error, since it is the record that cannot be read.
    private static func located(_ error: LedgerError, at record: CSVRecordGroup) -> LedgerError {
        let line = record.rows[0].line
        guard case let .parseError(_, message) = error else {
            return JournalParser.located(error, line: line, entry: record.wholeRecord)
        }
        return .inJournal(line: line, entry: record.wholeRecord, underlying: .parseError(line: line, message: message))
    }

    func group(_ rows: [CSVRecord]) -> CSVRecordGroup {
        CSVRecordGroup(rows: rows, names: rules.fieldNames)
    }

    /// How many records from `record` on the first `if` rule holding for it
    /// with a `skip` or an `end` drops: `Int.max` for `end`, `nil` for none.
    /// A `skip 0` drops nothing.
    private func skipped(_ record: CSVRecord) -> Int? {
        let row = group([record])
        for rule in rules.conditionals where rule.end || rule.skip ?? 0 > 0 {
            guard rule.groups(matching: row) != nil else { continue }
            return rule.end ? .max : rule.skip
        }
        return nil
    }

    /// How many records the `merge` of the first `if` rule holding for
    /// `record` that has one joins onto it, or the top-level `merge`'s.
    private func merge(for record: CSVRecordGroup) -> Int {
        let rule = rules.conditionals.first { $0.merge != nil && $0.groups(matching: record) != nil }
        return rule?.merge ?? rules.merge ?? 0
    }

    /// `entries` in hledger's order. Same-day runs are reversed first under
    /// `intra-day-reversed`; then the whole list is reversed when the records
    /// are newest first, which the `newest-first` rule says, or which the
    /// dates show as hledger 2.0 reads them: of the dates in the order they
    /// first turn up, the first is later than the last. Records all of one
    /// date are taken as oldest first.
    private func ordered(_ entries: [JournalParser.RawEntry]) -> [JournalParser.RawEntry] {
        var result = entries
        if rules.intraDayReversed {
            var start = 0
            while start < result.count {
                let date = result[start].header.date
                let end = result[start...].firstIndex { $0.header.date != date } ?? result.count
                result[start ..< end].reverse()
                start = end
            }
        }
        var seen: Set<JournalDate> = []
        let dates = result.map(\.header.date).filter { seen.insert($0).inserted }
        if rules.newestFirst || dates.first.flatMap { first in dates.last.map { first > $0 } } == true {
            result.reverse()
        }
        return result
    }
}
