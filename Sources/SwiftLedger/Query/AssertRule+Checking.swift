import Foundation

/// The parts of a rule's query, by what the report does with each.
private struct ReportQuery {
    /// What selects postings: every term but those below, and a `date2:`.
    var postings: [Query] = []
    /// `date:` terms at the top, which set the report's period instead.
    var dates: [PeriodExpression] = []
    var depths: [(pattern: Pattern?, depth: Int)] = []
    /// `balance:` and `change:` terms, `not:` in front of one included.
    var rows: [RowTest] = []

    struct RowTest {
        var negated: Bool
        var balance: Bool
        var test: AmountTest
    }

    init(_ query: Query) {
        let terms: [Query] = if case let .and(terms) = query { terms.flatMap(Self.conjuncts) } else { [query] }
        for term in terms {
            switch term {
            case let .date(period): dates.append(period)
            // A balance report, which a rule is checked as, passes over a
            // secondary date term, negated or not, as hledger's does.
            case .date2, .not(.date2): continue
            case let .depth(pattern, depth): depths.append((pattern, depth))
            case let .balance(test): rows.append(RowTest(negated: false, balance: true, test: test))
            case let .change(test): rows.append(RowTest(negated: false, balance: false, test: test))
            case let .not(.balance(test)): rows.append(RowTest(negated: true, balance: true, test: test))
            case let .not(.change(test)): rows.append(RowTest(negated: true, balance: false, test: test))
            default: postings.append(term)
            }
        }
    }

    private static func conjuncts(_ query: Query) -> [Query] {
        if case let .and(terms) = query { return terms.flatMap(conjuncts) }
        return [query]
    }

    var hasBalance: Bool {
        rows.contains(where: \.balance)
    }

    /// The account the row for `name` is under: clipped to the smallest
    /// depth a `depth:` term gives it, every account one row at depth 0.
    func row(of name: String) -> String {
        guard let depth = depths.filter({ $0.pattern?.matches(name) ?? true }).map(\.depth).min() else { return name }
        guard depth > 0 else { return "..." }
        return name.split(separator: ":", omittingEmptySubsequences: false).prefix(depth).joined(separator: ":")
    }

    func keeps(_ row: AssertRuleFailure.Row) -> Bool {
        rows.allSatisfy { rowTest in
            let amounts = rowTest.balance ? row.balance : row.change
            // A row with nothing in it is a zero in no commodity, and a sum
            // held in several passes when any one of them does.
            return (amounts.isEmpty ? [Amount(quantity: 0, commodity: "")] : amounts)
                .contains(where: rowTest.test.passes) != rowTest.negated
        }
    }
}

extension AssertRule {
    /// The checkpoints the rule fails at, in date order, for a journal whose
    /// entries are `entries` and whose postings are dated `journalSpan`.
    func failingCheckpoints(
        in entries: [[QueryPosting]], journalSpan: (start: JournalDate, end: JournalDate)?, today: JournalDate,
    ) -> [AssertRuleFailure.Checkpoint] {
        // A period hledger cannot work out fails the rule whole, and so
        // does one cut into more periods than `PeriodExpression.periodLimit`.
        let unevaluable = [AssertRuleFailure.Checkpoint(start: nil, end: nil, rows: [])]
        guard period?.isEvaluable ?? true else { return unevaluable }
        let report = ReportQuery(query)
        let selector = Query.and(report.postings)
        let selected = entries.flatMap { entry in
            entry.indices.filter { selector.matches($0, of: entry, today: today) }.map { entry[$0] }
        }.enumerated().sorted { lhs, rhs in
            lhs.element.date == rhs.element.date ? lhs.offset < rhs.offset : lhs.element.date < rhs.element.date
        }.map { (date: $0.element.date, account: report.row(of: $0.element.posting.accountName),
                 amount: $0.element.posting.amount) }

        guard let periods = checkpoints(report: report, journalSpan: journalSpan, today: today) else {
            return unevaluable
        }
        var running: [String: Ledger.CommoditySums] = [:]
        var next = selected.startIndex
        var failing: [AssertRuleFailure.Checkpoint] = []
        for (period, skipped) in periods {
            while next < selected.endIndex, period.start.map({ selected[next].date < $0 }) ?? false {
                Ledger.accumulate(selected[next].amount, into: &running[selected[next].account, default: [:]])
                next += 1
            }
            let earlier = report.hasBalance ? Set(running.keys) : []
            var changes: [String: Ledger.CommoditySums] = [:]
            while next < selected.endIndex, period.end.map({ selected[next].date < $0 }) ?? true {
                Ledger.accumulate(selected[next].amount, into: &changes[selected[next].account, default: [:]])
                Ledger.accumulate(selected[next].amount, into: &running[selected[next].account, default: [:]])
                next += 1
            }
            guard !skipped else { continue }
            let rows = earlier.union(changes.keys).sorted().map { account in
                AssertRuleFailure.Row(
                    account: account,
                    change: Ledger.amounts(from: changes[account] ?? [:]),
                    balance: Ledger.amounts(from: running[account] ?? [:]),
                )
            }.filter(report.keeps)
            if rows.isEmpty == expectsRows {
                failing.append(.init(start: period.start, end: period.end, rows: expectsRows ? [] : rows))
            }
        }
        return failing
    }

    /// The periods the rule is checked over, each marked when a `skip` line
    /// skips it.
    ///
    /// The span is the rule's period and its `date:` terms, intersected.
    /// A rule with no period expression has one checkpoint over it, open
    /// ends and all. One with a period expression is checked like `hledger
    /// bal -p`: the journal's own span fills an end both leave open, a span
    /// left empty is no checkpoint, and an interval cuts the span into
    /// periods. A check is skipped when a skipped day is among the days it
    /// examines: the period's last for a rule testing balances and no
    /// changes, which is where the balance is tested, and any of its days
    /// otherwise. `nil` when the interval cuts the span into more periods
    /// than `PeriodExpression.periodLimit`.
    private func checkpoints(
        report: ReportQuery, journalSpan: (start: JournalDate, end: JournalDate)?, today: JournalDate,
    ) -> [(period: AssertRuleFailure.Checkpoint, skipped: Bool)]? {
        let spans = ([period].compactMap(\.self) + report.dates).compactMap { try? $0.span(today: today) }
        let start = spans.compactMap(\.start).max()
        let end = spans.compactMap(\.end).min()
        guard period != nil else { return [(.init(start: start, end: end, rows: []), false)] }
        guard let first = start ?? journalSpan?.start, let last = end ?? journalSpan?.end else { return [] }
        guard let interval = period?.interval else {
            return first < last ? [(.init(start: first, end: last, rows: []), false)] : []
        }
        let skipped = skips.compactMap { try? $0.span(today: today) }
        let lastDayOnly = report.hasBalance && !report.rows.contains { !$0.balance }
        // A span left empty is still one period, as hledger cuts it: the one
        // from the end the expression or a `date:` term gave.
        let periods = first < last
            ? PeriodExpression.periods(of: interval, from: first, to: last, adjustingStart: start == nil)
            : PeriodExpression.periods(
                of: interval, from: start ?? last, to: (start ?? last).adding(.day, 1), adjustingStart: start == nil,
            )
        guard periods.count <= PeriodExpression.periodLimit else { return nil }
        return periods.map { period in
            let examined = (start: lastDayOnly ? period.end.adding(.day, -1) : period.start, end: period.end)
            let isSkipped = skipped.contains { skip in
                (skip.start.map { $0 < examined.end } ?? true) && (skip.end.map { $0 > examined.start } ?? true)
            }
            return (.init(start: period.start, end: period.end, rows: []), isSkipped)
        }
    }
}
