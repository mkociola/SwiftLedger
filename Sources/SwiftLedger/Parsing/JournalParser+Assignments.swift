// MARK: - Finishing a parse once every file is read

import Foundation

extension JournalParser {
    /// An entry as the parse read it, before its postings are resolved into a
    /// `Transaction`: the header, the posting lines as written, and what
    /// `Transaction` keeps besides them.
    struct RawEntry {
        var header: ParsedHeader
        var rawPostings: [RawPosting]
        var leadingComments: [String]
        /// The lines the entry was read from, for `Transaction.sourceText`,
        /// or `nil` for an entry generated from CSV data, which no file holds
        /// as text and which is held to no syntax a file reads back.
        var source: String?
        /// The header's 1-based line and its text, for locating an error
        /// found while finishing the entry the way `located(line:entry:)`
        /// locates one found while reading it.
        var lineNumber: Int
        var headerLine: String
        /// What the file tree declares that the entry balances by.
        var lots = LotContext()
    }

    /// What `parse(_:in:)` makes of one line or block: a finished item, an
    /// entry still to finish, or an `include` line with the files it read.
    enum ParsedItem {
        case item(JournalItem)
        case entry(RawEntry)
        case include(line: String, lineNumber: Int, files: [ParsedFile])
    }

    /// One file as `parse(_:in:)` read it, before `finish(_:)` turns it and
    /// the files it includes into a `Journal`.
    struct ParsedFile {
        var items: [ParsedItem]
        var style: JournalStyleCollector
        var lineEnding: LineEnding
        var file: URL?
        /// The rules file that generated the file's entries from CSV data,
        /// for `Journal.csvRules`.
        var rulesFile: URL?
    }

    /// A posting that writes a balance assertion and no amount: a balance
    /// assignment, as hledger reads it, which posts whatever brings the
    /// account to the asserted balance.
    static func isAssignment(_ raw: RawPosting) -> Bool {
        raw.amount == nil && raw.balanceAssertion != nil
    }

    /// The transaction `entry` reads as, its elided amounts resolved.
    func transaction(of entry: RawEntry) throws -> Transaction {
        let resolved = try resolveElisions(entry.rawPostings, year: entry.header.date.year, lots: entry.lots)
        let transaction = try Transaction(
            date: entry.header.date,
            auxDate: entry.header.auxDate,
            status: entry.header.status,
            code: entry.header.code,
            description: entry.header.description,
            postings: resolved.postings,
            comment: entry.header.comment,
            leadingComments: entry.leadingComments,
            written: resolved.written,
            checkingSyntax: entry.source != nil,
            lots: entry.lots,
        )
        // Keep the lines this came from, so that a transaction nobody edits is
        // written back exactly as the user wrote it.
        return entry.source.map(transaction.taggedWithSource) ?? transaction.datedAsCSVData
    }

    /// hledger refuses a balance assignment on a posting its comments date,
    /// since the posting would count at one date and be computed at another,
    /// and so does this, at the posting's line, with hledger's words.
    func requireUndatedAssignment(_ raw: RawPosting, year: Int, entry: String) throws {
        guard raw.amount == nil, let asserted = raw.balanceAssertion else { return }
        try located(line: raw.lineNumber, entry: entry) {
            let dated = try Self.posting(from: raw, amount: asserted).datedByComments(year: year)
            guard dated.date == nil else {
                let message = "Balance assignments and custom posting dates may not be combined"
                throw LedgerError.parseError(line: raw.lineNumber, message: message)
            }
        }
    }

    // MARK: - Balance assignments

    /// The journal of `file` and the files it includes, every balance
    /// assignment filled in.
    ///
    /// An assignment is computed the way hledger computes one, from the
    /// account's running balance at that point in the journal, so it cannot
    /// be read where it stands: the balance counts every posting dated before
    /// the entry, in whichever file and wherever in the file it is written.
    /// hledger's order is followed exactly. A posting of an entry with no
    /// assignment counts at its own date, `Posting.date` or else the entry's;
    /// an entry with an assignment is processed whole at the entry's date;
    /// and items of one date keep document order, an included file's entries
    /// standing at its `include` line. Within such an entry the postings are
    /// taken in order, the written amounts and the assignments first, each
    /// assignment seeing the postings above it, and the elided amount, if
    /// any, inferred from what they leave over.
    ///
    /// An error finishing an entry is located as one reading it would be: at
    /// the entry's line, and for an entry in an included file also at each
    /// `include` line that led there.
    func finish(_ file: ParsedFile) throws -> Journal {
        var next = 0
        // The replay walks every posting, so a journal with nothing to
        // finish, which is most journals, is spared it.
        guard Self.hasUnfinishedEntry(file) else { return journal(of: file, taking: [], next: &next) }

        var entries: [(entry: RawEntry, locate: (LedgerError) -> LedgerError)] = []
        var steps: [(date: JournalDate, step: ReplayStep)] = []
        Self.collect(file, locate: { $0 }, into: &entries, steps: &steps)
        // hledger 2.0 counts a balance without its costs throughout once the
        // file tree declares a commodity alias.
        let keepsCosts = file.style.commodityAliases.isEmpty
        let ruleAccounts = Self.ruleAccounts(file)
        for entry in entries {
            do {
                try Self.requireNoAssignmentToRuleAccount(entry.entry, ruleAccounts: ruleAccounts)
            } catch let error as LedgerError {
                throw entry.locate(error)
            }
        }

        // By ordinal, which is document order, since the replay below meets
        // the entries in date order and `journal(of:taking:next:)` takes
        // them back in the order the files write them.
        var resolved = [Transaction?](repeating: nil, count: entries.count)
        var running: [String: Ledger.CommoditySums] = [:]
        let byDate = steps.indices.sorted { lhs, rhs in
            steps[lhs].date == steps[rhs].date ? lhs < rhs : steps[lhs].date < steps[rhs].date
        }
        for index in byDate {
            switch steps[index].step {
            case let .posting(posting):
                Ledger.accumulate(posting.amount, into: &running[posting.measuredAccount, default: [:]])
            case let .entry(ordinal):
                do {
                    resolved[ordinal] = try assign(entries[ordinal].entry, running: &running, keepingCosts: keepsCosts)
                } catch let error as LedgerError {
                    throw entries[ordinal].locate(error)
                }
            }
        }
        return journal(of: file, taking: resolved.compactMap(\.self), next: &next)
    }

    /// The accounts the automated rules of `file` and the files it includes
    /// post to.
    private static func ruleAccounts(_ file: ParsedFile) -> Set<String> {
        file.items.reduce(into: file.style.ruleAccounts) { accounts, item in
            if case let .include(_, _, files) = item { files.forEach { accounts.formUnion(ruleAccounts($0)) } }
        }
    }

    /// Whether `file` or a file it includes holds an entry still to finish.
    private static func hasUnfinishedEntry(_ file: ParsedFile) -> Bool {
        file.items.contains { item in
            switch item {
            case .entry: true
            case let .include(_, _, files): files.contains(where: hasUnfinishedEntry)
            case .item: false
            }
        }
    }

    /// One thing the replay in `finish(_:)` meets: a posting already read, or
    /// an entry (by its index in the document-order list) still to finish.
    private enum ReplayStep {
        case posting(Posting)
        case entry(Int)
    }

    /// Walks `file` and the files it includes in document order, listing each
    /// posting and each unfinished entry with its date, and each unfinished
    /// entry with the way to locate an error in it: `locate` is the location
    /// of this file, and an included file's wraps it in the `include` line.
    private static func collect(
        _ file: ParsedFile,
        locate: @escaping (LedgerError) -> LedgerError,
        into entries: inout [(entry: RawEntry, locate: (LedgerError) -> LedgerError)],
        steps: inout [(date: JournalDate, step: ReplayStep)],
    ) {
        for item in file.items {
            switch item {
            case let .item(.transaction(transaction)):
                for posting in transaction.postings {
                    steps.append((posting.date ?? transaction.date, .posting(posting)))
                }
            case .item:
                continue
            case let .entry(entry):
                steps.append((entry.header.date, .entry(entries.count)))
                entries.append((entry, { locate(located($0, line: entry.lineNumber, entry: entry.headerLine)) }))
            case let .include(_, lineNumber, files):
                for child in files {
                    let path = child.file?.path ?? ""
                    collect(child, locate: { error in
                        let inFile = LedgerError.inIncludedFile(path, underlying: error)
                        return locate(.inJournal(line: lineNumber, entry: nil, underlying: inFile))
                    }, into: &entries, steps: &steps)
                }
            }
        }
    }

    /// `entry` with each assignment posting given the amounts it assigns,
    /// finished into a transaction, and `running` advanced by every posting
    /// of the entry: the written and assigned ones as they are met, so that an
    /// assignment sees the postings above it, and the inferred ones once the
    /// elision is resolved.
    private func assign(
        _ entry: RawEntry, running: inout [String: Ledger.CommoditySums], keepingCosts: Bool,
    ) throws -> Transaction {
        // ponytail: copies every account's sums per assignment entry; track the entry's own postings if that shows.
        let before = running
        var postings: [RawPosting] = []
        var legs: [[Int]] = []
        let dates = try Self.postingDates(of: entry, countingEarlier: &running)
        // A priced posting dated before the entry is in the balance every
        // assignment in it measures, its cost with it, wherever it is written.
        let year = entry.header.date.year
        let isEarlier = { (date: JournalDate?) in date.map { $0 < entry.header.date } == true }
        // One dated after it is in neither the balance measured nor the costs
        // taken back with it.
        let isMeasured = { (date: JournalDate?) in date.map { $0 == entry.header.date } ?? true }
        let isPriced = { (raw: RawPosting) in keepingCosts && raw.amount != nil && raw.price != nil }
        var priced = zip(entry.rawPostings, dates).filter { isPriced($0) && isEarlier($1) }.map(\.0)
        for (raw, date) in zip(entry.rawPostings, dates) {
            guard Self.isAssignment(raw), let asserted = raw.balanceAssertion else {
                if let amount = raw.amount, isMeasured(date) {
                    Ledger.accumulate(amount, into: &running[raw.measuredAccount, default: [:]])
                }
                if isPriced(raw), isMeasured(date) { priced.append(raw) }
                postings.append(raw)
                continue
            }
            // With a cost, hledger 2.0 keeps the costed amount whole and posts
            // it beside whatever clears the measured balance, since an amount
            // with a cost does not net against one without.
            let cost = raw.assertionCost
            var amounts = Self.assigned(
                cost == nil ? asserted : asserted * 0,
                operator: raw.balanceAssertionOperator, to: raw.measuredAccount, in: running, priced: priced,
            )
            if cost != nil { amounts = amounts.filter { $0.amount.quantity != .zero } + [(asserted, cost)] }
            // Every leg is the line's, so each has the secondary date its
            // comment writes, as hledger 2.0 dates them, the comment itself
            // going on the first.
            let date2 = try Self.posting(from: raw, amount: asserted).datedByComments(year: year).date2
            legs.append(Array(postings.count ..< postings.count + amounts.count))
            // The line's own fields go where `postings(from:amounts:year:)`
            // puts them. The assertion goes on the last leg, where hledger
            // prints it and where `Ledger.checkBalanceAssertions()` checks it
            // once every amount the line moved is counted: on an earlier leg
            // a `==` assertion would be checked before the other commodity
            // was cleared, and pass where hledger fails it.
            for (index, (amount, price)) in amounts.enumerated() {
                var leg = raw
                leg.amount = amount
                // A lot subaccount's name gives no lot to an amount assigned
                // to it, as hledger 2.0 reads it, any more than to an elided one.
                leg.costBasis = nil
                leg.balanceAssertion = index == amounts.count - 1 ? asserted : nil
                leg.price = price
                leg.comment = index == 0 ? raw.comment : nil
                leg.date2 = date2
                leg.movesNothing = amount == Self.zero
                leg.trailingComments = index == amounts.count - 1 ? raw.trailingComments : []
                postings.append(leg)
                Ledger.accumulate(amount, into: &running[raw.measuredAccount, default: [:]])
                // A cost this leg takes back is gone for the next assignment,
                // which hledger 2.0 has post nothing more for it.
                if isPriced(leg) { priced.append(leg) }
            }
        }
        var assigned = entry
        assigned.rawPostings = postings
        let transaction = try transaction(of: assigned)
        try Self.requireNoExchange(within: legs, of: transaction, posted: postings.count, lots: entry.lots)
        running = before
        for posting in transaction.postings {
            Ledger.accumulate(posting.amount, into: &running[posting.measuredAccount, default: [:]])
        }
        return transaction
    }

    /// What an assignment of `asserted` to `account` posts, given the
    /// running balances, as hledger 2.0 computes it.
    ///
    /// hledger works out the balance the account is to have and posts the
    /// difference from the balance it measures. The balance measured is the
    /// account's own for `=` and `==`, and the account's and its
    /// subaccounts' for `=*` and `==*`. The balance to have is the asserted
    /// amount, and for `=` and `=*` also whatever else the measured balance
    /// holds, since a single-commodity assertion speaks of one commodity; for
    /// `==` and `==*` it is the asserted amount alone, since the assertion
    /// says the account holds nothing else. So `=` and `=*` post the
    /// difference in the one commodity, `==` also clears the others the
    /// account holds, and `==*` the others the subtree holds. hledger 1 let
    /// `=*` clear a commodity only the subaccounts held, which 2.0 fixed as a
    /// bug (hledgerorg/hledger#2772). Every kind of posting counts, as in
    /// `Ledger.checkBalanceAssertions()`. An amount of zero is dropped, as
    /// hledger drops it, and an assignment that moves nothing at all posts a
    /// single zero in no commodity, which is the `0` hledger prints for it.
    ///
    /// Costs from earlier entries play no part, nor does the assignment's
    /// own (`assign` adds it). But within the entry, hledger 2.0 keeps an
    /// amount the account took with a cost (`priced`) apart from the rest of
    /// its commodity: clearing the commodity posts it back with the same
    /// cost, after the costless remainder, so that the entry balances by
    /// that cost. `2 X @ €5` then `== €17` posts `-2 X @ €5` and `€17`.
    /// It does not once the file tree declares a commodity alias, which the
    /// caller tells by passing no `priced` amounts.
    private static func assigned(
        _ asserted: Amount, operator kind: BalanceAssertionOperator, to account: String,
        in running: [String: Ledger.CommoditySums], priced: [RawPosting],
    ) -> [(amount: Amount, price: PostingPrice?)] {
        var measured: Ledger.CommoditySums = [:]
        let counts = { (name: String) in
            kind.isInclusive ? Ledger.isInSubtree(name, prefix: account) : name == account
        }
        for (name, sums) in running where counts(name) {
            for (commodity, sum) in sums {
                measured[commodity, default: (.zero, sum.isPrefix)].quantity += sum.quantity
            }
        }
        var toHave: Ledger.CommoditySums = kind.isTotal ? [:] : measured
        toHave[asserted.commodity] = (asserted.quantity, asserted.commodityIsPrefix)
        var posted: Ledger.CommoditySums = measured.mapValues { (-$0.quantity, $0.isPrefix) }
        for (commodity, sum) in toHave {
            posted[commodity, default: (.zero, sum.isPrefix)].quantity += sum.quantity
        }
        // A commodity the assignment clears takes its priced amounts back
        // with their costs, and the costless remainder is what is left.
        let cleared = Set(measured.keys).filter { kind.isTotal || $0 == asserted.commodity }
        var backed: [(amount: Amount, price: PostingPrice)] = []
        for item in priced where counts(item.measuredAccount) {
            guard let amount = item.amount, let price = item.price, cleared.contains(amount.commodity) else { continue }
            posted[amount.commodity]?.quantity += amount.quantity
            let index = backed.firstIndex { $0.amount.commodity == amount.commodity && goBack($0.price, price) }
            if let index {
                backed[index] = merged(backed[index], with: (amount * -1, price))
            } else {
                backed.append((amount * -1, price))
            }
        }
        let legs = Ledger.amounts(from: posted).flatMap { amount in
            let costed = backed.filter { $0.amount.commodity == amount.commodity && !$0.amount.isZero }
            return (amount.isZero ? [] : [(amount, nil)]) + costed.map { ($0.amount, Optional($0.price)) }
        }
        return legs.isEmpty ? [(Amount(quantity: .zero, commodity: ""), nil)] : legs
    }

    /// Whether amounts priced `lhs` and `rhs` go back as one amount, as
    /// hledger 2.0 sums them: at the same unit price, or at any total price
    /// in the same commodity.
    private static func goBack(_ lhs: PostingPrice, _ rhs: PostingPrice) -> Bool {
        guard case let .total(left) = lhs, case let .total(right) = rhs else { return lhs == rhs }
        return left.commodity == right.commodity
    }

    /// Two amounts taken back together (`goBack`), as one. A total price is
    /// the cost of the whole amount, so the costs add, each with the sign of
    /// its quantity, as hledger 2.0 adds them: `2 X @@ €10` and `3 X @@ €10`
    /// go back as `-5 X @@ €20`, `2 X @@ €10` and `-1 X @@ €10` as
    /// `-1 X @@ €0`, and `2 X @@ €10` and `3 X @@ €12` as `-5 X @@ €22`.
    private static func merged(
        _ lhs: (amount: Amount, price: PostingPrice), with rhs: (amount: Amount, price: PostingPrice),
    ) -> (amount: Amount, price: PostingPrice) {
        let amount = lhs.amount + rhs.amount
        guard case .total = lhs.price else { return (amount, lhs.price) }
        let cost = lhs.price.cost(of: lhs.amount.quantity) + rhs.price.cost(of: rhs.amount.quantity)
        return (amount, .total(amount.quantity < 0 ? cost * -1 : cost))
    }

    /// `file` as a `Journal`, each unfinished entry replaced by its
    /// transaction in `resolved`, which holds them in document order.
    private func journal(of file: ParsedFile, taking resolved: [Transaction], next: inout Int) -> Journal {
        var items: [JournalItem] = []
        for item in file.items {
            switch item {
            case let .item(item):
                items.append(item)
            case .entry:
                items.append(.transaction(resolved[next]))
                next += 1
            case let .include(line, _, files):
                let journals = files.map { self.journal(of: $0, taking: resolved, next: &next) }
                items.append(.include(IncludedFiles(line: line, journals: journals)))
            }
        }
        var journal = Journal(items: items, style: file.style, lineEnding: file.lineEnding, file: file.file)
        journal.csvRules = file.rulesFile
        return journal
    }
}
