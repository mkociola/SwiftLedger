import Foundation

/// Manages a `Ledger` and optional persistence.
public final class LedgerManager {
    private var ledger: Ledger
    private let store: (any LedgerStore)?
    /// Whether the journal is one an edit of plain entries need not be
    /// read again for (`Journal.readsEntriesAlone`), or `nil` until an
    /// edit asks, and again after any edit that did read it again. Kept so
    /// that adding entries one after another walks the journal once, not
    /// once per entry.
    private var readsEntriesAlone: Bool?
    /// What the journal declares for an entry that holds a lot
    /// (`LotContext`), kept beside `readsEntriesAlone` and for as long: an
    /// edit that is not read again changes no declaration.
    private var declaredLots: LotContext?
    /// Each value handed to `add` or `replace` that the reading gave back
    /// as another value (parser-only fields such as a price's places, or a
    /// spelling the file it lands in does not write), mapped to that
    /// reading, so the caller's value, which an undo step holds, still finds
    /// the entry. Never pruned, because a stale value cannot misfire: it
    /// resolves only to the exact entry its own write produced, and that
    /// entry is gone once anyone edits it. Known limit: an entry whose
    /// balance assignment a later edit above it recomputes no longer answers
    /// to the value it was written from.
    private var writtenAs: [Transaction: Transaction] = [:]

    public init(store: (any LedgerStore)? = nil) throws {
        self.store = store
        ledger = try store?.load() ?? Ledger()
    }

    // MARK: - Mutations

    /// Adds `item` and persists the result.
    ///
    /// Atomic: if the store's `save` throws, the in-memory ledger is
    /// left unchanged, so callers can safely retry.
    ///
    /// A transaction built in code is refused, with the balance error
    /// `Transaction.init` throws, when the journal would write it with more
    /// digits than it balances at: the file would not load back. See
    /// `balance(of:)`. A `.directive` holding `\n` is refused with
    /// `LedgerError.lineBreakInField("directive")`, for the reason the case
    /// itself gives, and any other directive line the next parse would
    /// refuse where it lands is refused with the parser's own error (issue
    /// #130).
    ///
    /// Added at the end of a file that ends in a newline, the item goes in
    /// front of that newline, so the file still ends in one: a line added
    /// to it later starts a line of its own, and removing the item gives the
    /// file back byte for byte. The newline is taken out before the item is
    /// appended, so that `Journal.append(_:)` sees the line the item really
    /// lands under when it decides whether an indented comment line of an
    /// entry would be taken by the posting above. An entry stays below the
    /// newline when the file ends in comment lines: directly under them it
    /// would make them its own, and removing it would delete them.
    public func add(_ item: JournalItem) throws {
        let item = item.asWritten
        var journal = ledger.journal
        var atEnd = journal.openBlockCommentIndex == nil && journal.items.last == .blank
        if case .transaction = item, case .comment = journal.items.dropLast().last { atEnd = false }
        let newline = atEnd ? journal.items.removeLast() : nil
        journal.append(item)
        if let newline { journal.items.append(newline) }
        let updated = Ledger(journal: journal)
        try requireReloadable(item, formats: ledger.journal.commodityFormats)
        try commit(updated, after: [item], writing: [item])
    }

    /// Takes `updated`, the ledger after an edit of `items` that writes
    /// `written`, as the next load reads it (`reloaded(_:after:writing:)`),
    /// and saves that reading. Nothing is saved, and the ledger in memory
    /// stays as it is, when the reading refuses the edit or the store's
    /// `save` throws.
    ///
    /// The reading is what is saved, and not `updated`, because a store
    /// may keep the ledger it is handed rather than its text: kept as
    /// `updated`, a balance assignment below the edit would come back from
    /// `reload()` posting what it posted before the edit. The reading
    /// writes the same text, and carries the files' edit marks over, so a
    /// store that writes text writes what it would have.
    ///
    /// The reading costs a parse of every file, which an importer adding
    /// entries in a loop would pay once per entry. So it is left out where
    /// it cannot differ from `updated`: in a journal that reads each entry
    /// alone, edited only in entries that are read alone too and that are
    /// written afresh. An entry that carries the lines it was parsed from
    /// replays them, read under whatever was in force where they stood, so
    /// it is always read where it lands, and so is one with a price built
    /// in code, which the reading gives the places it is written with. So is
    /// one with an amount expression, whose line the serializer may write as
    /// its value instead, which the reading then books without the line.
    private func commit(_ updated: Ledger, after items: [JournalItem], writing written: [JournalItem] = []) throws {
        let alone = readsEntriesAlone ?? ledger.journal.readsEntriesAlone
        let skips = alone && items.allSatisfy(\.isEntryReadAlone) && written.allSatisfy { item in
            guard let entry = item.transaction, entry.sourceText == nil else { return false }
            return entry.postings.allSatisfy { ($0.price == nil || $0.priceDigits != nil) && $0.expressionLine == nil }
        }
        let reloaded = skips ? updated : try Self.reloaded(updated, after: items, writing: written)
        try store?.save(reloaded)
        ledger = reloaded
        (readsEntriesAlone, declaredLots) = skips ? (true, declaredLots) : (nil, nil)
        for case let .transaction(entry) in written where !skips {
            let copies = reloaded.journal.transactions.filter { $0.id == entry.id }
            if copies.count == 1, copies[0] != entry { writtenAs[entry] = copies[0] }
        }
    }

    /// `item`, or the entry its write was read back as (`writtenAs`) when
    /// the journal holds no exact match.
    private func kept(_ item: JournalItem) -> JournalItem {
        guard let entry = item.transaction, let kept = writtenAs[entry] else { return item }
        return ledger.journal.file(holding: item) == nil ? .transaction(kept) : item
    }

    /// The journal's `LotContext`, read from it once per reading.
    private func lots() -> LotContext {
        if let declaredLots { return declaredLots }
        let lots = LotContext(journal: ledger.journal)
        declaredLots = lots
        return lots
    }

    /// Removes the first occurrence of `item` from the journal.
    ///
    /// Equality is value-based: if the journal contains two structurally
    /// identical items, only the first one is removed. A value handed to
    /// `add(_:)` or `replace(_:with:)` finds the entry it was written as,
    /// until that entry is edited again (`writtenAs`).
    ///
    /// Removing a directive line rereads the journal, as adding one does, so
    /// the entries below it are booked as the saved file books them, and a
    /// removal that would leave the file unreadable is refused with the
    /// parser's error (`reloaded(_:after:writing:)`).
    ///
    /// - Returns: `true` if a matching item was found and removed;
    ///   `false` if no match exists.
    /// - Throws: `LedgerError.generatedEntry` for an entry generated from
    ///   CSV data, any error raised by the store's `save` method, or one
    ///   raised by the parser for a directive line the file needs.
    @discardableResult
    public func remove(_ item: JournalItem) throws -> Bool {
        let item = kept(item.asWritten)
        try requireEditable(item)
        var updated = ledger
        guard updated.remove(item) else { return false }
        try commit(updated, after: [item])
        return true
    }

    /// Replaces the first occurrence of `item` with `replacement`, keeping its
    /// position in the file, and persists the result.
    ///
    /// One write, so an edit cannot half-apply: `remove` then `add` leaves the
    /// journal briefly without the entry, and a failed `add` has to be unwound
    /// by hand. Nothing to unwind here — either the save succeeds and the
    /// in-memory ledger advances with it, or neither happens.
    ///
    /// A replacement built in code is refused the way `add` refuses one, before
    /// anything is written. An original that is not in the journal is reported
    /// first: `false`, whatever the replacement is. An entry `Ledger`
    /// derived by tracking lots, as `transactions(from:to:)` lists them,
    /// finds the entry it was derived from and is written as that one. The
    /// original is found as `remove(_:)` finds it.
    ///
    /// - Parameter allowingDroppedLots: Whether the replacement may leave out
    ///   lots the original wrote. Pass `true` only for an edit that takes a
    ///   lot away on purpose, one the user removed or an undo of one they
    ///   added: it covers every lot in the entry, and the file keeps no other
    ///   record of what the units cost.
    /// - Returns: `true` if a matching item was found and replaced;
    ///   `false` if no match exists, in which case nothing was written.
    /// - Throws: `LedgerError.generatedEntry` for an entry generated from
    ///   CSV data, before anything is written, and
    ///   `LedgerError.droppedCostBasis` for a replacement that leaves out a
    ///   lot the original wrote (`Transaction.requireKeepsLots(of:)`), unless
    ///   `allowingDroppedLots` is `true`.
    @discardableResult
    public func replace(
        _ item: JournalItem, with replacement: JournalItem, allowingDroppedLots: Bool = false,
    ) throws -> Bool {
        let (item, replacement) = (kept(item.asWritten), replacement.asWritten)
        try requireEditable(item)
        var updated = ledger
        guard updated.replace(item, with: replacement) else { return false }
        if !allowingDroppedLots, case let .transaction(original) = item, case let .transaction(rebuilt) = replacement {
            try rebuilt.requireKeepsLots(of: original)
        }
        try requireReloadable(replacement, formats: formats(replacing: item))
        try commit(updated, after: [item, replacement], writing: [replacement])
        return true
    }

    /// Refuses to change an entry generated from CSV data
    /// (`Journal.isGenerated(_:)`) with `LedgerError.generatedEntry`: the
    /// CSV and its rules make it afresh on every load, so an edit would be
    /// lost on the next one, and nothing is written.
    private func requireEditable(_ item: JournalItem) throws {
        guard let origin = ledger.journal.file(holding: item), let rules = origin.csvRules else { return }
        throw LedgerError.generatedEntry((origin.file ?? rules).path)
    }

    /// Refuses an item the serializer would write as lines the next parse,
    /// or hledger, refuses, `formats` being the styles of the file it lands
    /// in: the top file for `add`, which puts every item there, and the file
    /// holding the original for `replace`.
    ///
    /// A transaction that still carries the lines it was parsed from is
    /// replayed verbatim and was checked when it was read, so it passes: that
    /// is what lets a removed entry be put back exactly as it was. One built
    /// in code is held to the digits that file writes it in, with the
    /// balance error `Transaction.init` throws, as `balance(of:)` says. One generated from CSV data
    /// carries no lines either, and is held to the syntax checks `init`
    /// spared it (`Transaction.requireWritable()`): a line break or a `*` it
    /// kept from the CSV would be written as other lines, or as a status.
    ///
    /// A `.directive` holding `\n` is refused for the reason
    /// `JournalItem.directive` gives (issue #72), and so is an `.include`
    /// whose line holds one, since its line is written the same way. Only `\n`, unlike
    /// `Transaction.requireOneLine`: the parser keeps a lone `\r` in a
    /// directive line, as hledger reads past one, so a directive read from the
    /// file has to go back in. Any other directive line is read where it
    /// lands, by the next parse itself: at the margin it may open with no
    /// word hledger knows or be a `D` or `decimal-mark` line hledger cannot
    /// read, indented it may belong to no block above it, and inside an open
    /// `comment` block it is text that reads back as it came. Only a parse of
    /// the journal as it would be saved knows all of that, so
    /// `reloaded(_:after:writing:)` writes and reads `updated` once before the store
    /// sees it (issue #130).
    ///
    /// An entry that holds a lot balances by what the journal declares, a
    /// Gain account or a commodity tagged `lots:`, wherever it declares it
    /// (`LotContext`), as it would when the file is next read.
    private func requireReloadable(_ item: JournalItem, formats: [String: CommodityFormat]) throws {
        switch item {
        case let .directive(text):
            if text.unicodeScalars.contains("\n") { throw LedgerError.lineBreakInField("directive") }
        case let .include(included):
            if included.line.unicodeScalars.contains("\n") { throw LedgerError.lineBreakInField("directive") }
        case let .transaction(transaction) where transaction.sourceText == nil:
            try transaction.requireWritable()
            try Transaction.requireBalanced(transaction.postings, formats: formats, lots: lots())
        default:
            break
        }
    }

    /// Whether `postings` balance as this journal would write them: the answer
    /// `add` gives, without throwing, and with `replacing` the item to be
    /// replaced, the answer `replace` gives.
    ///
    /// A number is padded to the digits the journal writes its commodity
    /// with, and an entry is held to the digits it is written in, unless it
    /// balances only at fewer, `-1 USD` against `1 EUR @ 1.5 USD` say, and
    /// is then written at the digits its numbers need
    /// (`TransactionBalancing.formats(_:writing:)`). The digits are those of
    /// the file the entry lands in: the top file for a new entry, and for a
    /// replacement the file holding the original, which for an entry read
    /// from an included file is that file. An entry that holds a lot is
    /// balanced by what the journal declares (`LotContext`).
    public func balance(
        of postings: [Posting],
        replacing original: JournalItem? = nil,
    ) -> (real: BalanceVerdict, bracketed: BalanceVerdict) {
        TransactionBalancing.verdicts(of: postings, formats: formats(replacing: original), lots: lots())
    }

    /// The styles of the file an item lands in: the one holding `original`,
    /// or the top file for a new item or one no file holds.
    private func formats(replacing original: JournalItem?) -> [String: CommodityFormat] {
        (original.flatMap(ledger.journal.file(holding:)) ?? ledger.journal).commodityFormats
    }

    /// Removes the `account` directive declaring `name` and persists the result.
    ///
    /// Atomic in the same way as `remove(_:)`: nothing is written when no line
    /// declares `name`, and if the store's `save` throws the in-memory ledger is
    /// left unchanged, so callers can safely retry.
    ///
    /// - Returns: The directive removed — `type` and `comment` included, ready
    ///   to hand back to `add(_:)` as an undo step — or `nil` if `name` was not
    ///   declared. The indented lines under the directive go with it, and
    ///   `add(_:)` writes them back under it
    ///   (`Journal.removeAccountDirective(named:)`).
    /// - Throws: The parser's error when the file would no longer load, a
    ///   lot sale left unbalanced by removing the Gain account it books its
    ///   gain to say, and nothing is written; or any error raised by the
    ///   store's `save` method.
    @discardableResult
    public func removeAccountDirective(named name: String) throws -> AccountDirective? {
        var updated = ledger
        guard let removed = updated.removeAccountDirective(named: name) else { return nil }
        try commit(updated, after: [.accountDirective(removed)])
        return removed
    }

    // MARK: - Queries

    /// The journal as it currently stands: its items in document order, the
    /// unmodelled directive lines it preserves, and the display style its own
    /// text implies.
    ///
    /// Read-only. Every mutation goes through this type so that the file and
    /// the value in memory cannot disagree.
    public var currentJournal: Journal {
        ledger.journal
    }

    /// The `account` directive declaring `name`, or `nil` when the account is
    /// inferred from postings rather than declared.
    public func accountDirective(named name: String) -> AccountDirective? {
        ledger.accountDirective(named: name)
    }

    public func accounts() -> [Account] {
        ledger.accounts
    }

    public func balance(for accountName: String, asOf: JournalDate? = nil) -> [Amount] {
        ledger.balance(for: accountName, asOf: asOf)
    }

    public func subtreeBalance(forPrefix prefix: String, asOf: JournalDate? = nil) -> [Amount] {
        ledger.subtreeBalance(forPrefix: prefix, asOf: asOf)
    }

    public func subtreeBalanceSeries(
        forPrefix prefix: String,
        from: JournalDate,
        to: JournalDate, // swiftlint:disable:this identifier_name
    ) -> [[Amount]] {
        ledger.subtreeBalanceSeries(forPrefix: prefix, from: from, to: to)
    }

    public func incomeStatementSeries(
        bucketStarts: [JournalDate],
        to: JournalDate, // swiftlint:disable:this identifier_name
    ) -> [(revenues: [Amount], expenses: [Amount])] {
        ledger.incomeStatementSeries(bucketStarts: bucketStarts, to: to)
    }

    public func balanceMatrix(
        bucketStarts: [JournalDate],
        to: JournalDate, // swiftlint:disable:this identifier_name
        including: (@Sendable (Transaction) -> Bool)? = nil,
    ) -> BalanceMatrix {
        ledger.balanceMatrix(bucketStarts: bucketStarts, to: to, including: including)
    }

    public func transactions(for accountName: String) -> [Transaction] {
        ledger.transactions(for: accountName)
    }

    public func transactions(forPrefix prefix: String) -> [Transaction] {
        ledger.transactions(forPrefix: prefix)
    }

    // swiftlint:disable:next identifier_name
    public func transactions(from: JournalDate? = nil, to: JournalDate? = nil) -> [Transaction] {
        ledger.transactions(from: from, to: to)
    }

    public func balanceSheet(asOf: JournalDate? = nil) -> BalanceSheet {
        BalanceSheet(ledger: ledger, asOf: asOf)
    }

    // swiftlint:disable:next identifier_name
    public func incomeStatement(from: JournalDate? = nil, to: JournalDate? = nil) -> IncomeStatement {
        IncomeStatement(ledger: ledger, from: from, to: to)
    }

    public func accountStatement(
        for accountName: String,
        from: JournalDate? = nil,
        // swiftlint:disable:next identifier_name
        to: JournalDate? = nil,
    ) -> AccountStatement {
        AccountStatement(ledger: ledger, accountName: accountName, from: from, to: to)
    }

    /// Reloads from the store if one is present.
    public func reload() throws {
        guard let activeStore = store else { return }
        ledger = try activeStore.load()
        (readsEntriesAlone, declaredLots, writtenAs) = (nil, nil, [:])
    }
}
