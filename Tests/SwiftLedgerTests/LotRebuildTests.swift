import Foundation
@testable import SwiftLedger
import Testing

/// An entry holding a lot that an editor rebuilds, to rename it say, reads
/// back as the file it came from read: every lot journal of the conformance
/// corpus, which `HledgerConformanceTests` holds to hledger's reading, is
/// written again with each entry rebuilt through `Transaction.init`, and read
/// again, and has to give the same entries, balances, lots and lot failures.
@Suite("rebuilding an entry that holds a lot") struct LotRebuildTests {
    static var journals: [String] {
        HledgerConformanceTests.journals.filter { $0.hasPrefix("lot-") }
    }

    @Test(arguments: journals)
    func `an entry rebuilt from the journal reads as the file did`(name: String) throws {
        guard let (journal, ledger) = try Self.read(name) else { return }
        try Self.expectSameReading(of: Self.rebuilt(journal, from: journal.transactions), as: ledger, name)
    }

    /// An entry `Ledger` derives, its lots named and gains filled in, that
    /// an editor hands back rebuilt writes what the file wrote, not what
    /// was derived from it.
    @Test(arguments: journals)
    func `an entry rebuilt from its derived reading reads as the file did`(name: String) throws {
        guard let (journal, ledger) = try Self.read(name) else { return }
        try Self.expectSameReading(of: Self.rebuilt(journal, from: ledger.transactions()), as: ledger, name)
    }

    /// A sale renamed through `LedgerManager` is written as the file wrote
    /// it: not the lot AVERAGE took from, nor the gain `Ledger` generated.
    @Test
    func `a renamed sale writes nothing derived`() throws {
        let text = "commodity ABC  ; lots: AVERAGE\n\n"
            + "2026-01-10 Bought\n    assets:stocks  1 ABC @ $10\n    assets:cash\n\n"
            + "2026-01-11 Bought\n    assets:stocks  2 ABC @ $11\n    assets:cash\n\n"
            + "2026-02-01 Sold\n    assets:stocks  -1 ABC @ $20\n    assets:cash\n"
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let sold = try #require(Ledger(journal: manager.currentJournal).transactions().last)
        #expect(sold.postings.map(\.lotType) == [.dispose, nil, .gain])
        let renamed = try Transaction(
            id: sold.id, date: sold.date, description: "Sold, renamed", postings: sold.postings,
            balancedIn: manager.currentJournal,
        )
        #expect(try manager.replace(.transaction(sold), with: .transaction(renamed)))
        let written = JournalSerializer().serialize(manager.currentJournal)
        #expect(written.hasSuffix("2026-02-01 Sold, renamed\n    assets:stocks  -1 ABC @ $20\n    assets:cash\n"))
        #expect(try Ledger(journal: JournalParser().parse(written)).checkLots().isEmpty)
    }

    /// A gift's elided line reused in a sale is written out, since the
    /// sale's amounts would fill it with nothing, and balances as the next
    /// parse reads it: a written disposal, the gain beside it left out.
    @Test
    func `an elided disposal reused in a sale balances as written out`() throws {
        let text = "commodity ABC  ; lots:\n\n"
            + "2026-01-10 Bought\n    assets:a  10 ABC @ $0\n    assets:cash\n\n"
            + "2026-02-01 Gave\n    expenses:gifts  10 ABC\n    assets:a\n"
        var journal = try JournalParser().parse(text)
        let gift = try #require(journal.transactions.last)
        let source = try #require(gift.postings.last)
        #expect(source.isElided)
        let dollars = { (quantity: Decimal) in Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true) }
        let cash = Posting(accountName: "assets:cash", amount: dollars(550))
        let gain = Posting(accountName: "revenues:gain", amount: dollars(-550))
        let sale = try Transaction(
            id: gift.id, date: gift.date, description: "Sold", postings: [cash, gain, source], balancedIn: journal,
        )
        let replaced = journal.replace(.transaction(gift), with: .transaction(sale))
        #expect(replaced)
        let written = JournalSerializer().serialize(journal)
        #expect(written.hasSuffix("-10 ABC\n"))
        #expect(try Ledger(journal: JournalParser().parse(written)).checkLots().isEmpty)
        #expect(Ledger(journal: journal).checkLots().isEmpty)
    }

    /// A derived posting encodes what its file writes beside what it was
    /// read as, and decodes as a posting a journal holds, which `Ledger`
    /// reads again.
    @Test
    func `a derived posting decodes with no lot reading`() throws {
        let text = "commodity ABC  ; lots:\n\n2026-01-10 Bought\n    assets:stocks  1 ABC @ $10\n    assets:cash\n"
        let bought = try #require(Ledger(journal: JournalParser().parse(text)).transactions().first)
        #expect(bought.postings[0].lotType == .acquire)
        let data = try JSONEncoder().encode(bought.postings[0])
        #expect(try !#require(String(bytes: data, encoding: .utf8)).contains("lotReading"))
        #expect(try JSONDecoder().decode(Posting.self, from: data).lotType == nil)
    }

    /// A sale added in code is written in its commodity's style, `$1.00`,
    /// and its written gain is checked at the places the file will hold, in
    /// memory as once the file is read again.
    @Test
    func `an entry added in code is checked at the digits its file writes`() throws {
        let text = "commodity ABC  ; lots:\n\n"
            + "2026-01-10 Bought\n    assets:stocks  8 ABC @@ $3.00\n    assets:cash\n"
        let ledger = try Ledger(journal: JournalParser().parse(text))
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: ledger))
        let dollars = { (quantity: Decimal) in Amount(quantity: quantity, commodity: "$", commodityIsPrefix: true) }
        let one = Amount(quantity: -1, commodity: "ABC")
        let sold = try Transaction(
            date: JournalDate(year: 2026, month: 2, day: 1), description: "Sold",
            postings: [
                Posting(accountName: "assets:stocks", amount: one, price: .perUnit(dollars(1))),
                Posting(accountName: "assets:cash", amount: dollars(1)),
                Posting(accountName: "revenues:gain", amount: dollars(#require(Decimal(string: "-0.6")))),
            ],
            balancedIn: manager.currentJournal,
        )
        try manager.add(.transaction(sold))
        let written = JournalSerializer().serialize(manager.currentJournal)
        #expect(written.contains("$-0.60") || written.contains("-$0.60"))
        let inMemory = Ledger(journal: manager.currentJournal).checkLots().map(\.kind)
        #expect(inMemory == [.wrongGain])
        #expect(try Ledger(journal: JournalParser().parse(written)).checkLots().map(\.kind) == inMemory)
    }

    /// The fee's total pays for the units split off the source for it, as a
    /// price per unit does, so the elided line has nothing left to pay, and
    /// the two units realise $20 less $2 each. hledger 2.0 charges the line
    /// $80 instead (`HledgerConformanceTests.knownDivergences`).
    @Test
    func `a fee at a total price reads as at the same price per unit`() throws {
        let (_, total) = try #require(try Self.read("lot-xfer-fee-total-price-elided"))
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Conformance/lot-xfer-fee-total-price-elided.journal")
        let text = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "ABC @@ $40", with: "ABC @ $20")
        let unit = try Ledger(journal: JournalParser().parse(text))
        for ledger in [total, unit] {
            #expect(ledger.checkLots().isEmpty)
            let postings = try #require(ledger.transactions().last).postings
            #expect(!postings.contains { $0.accountName == "assets:cash" && !$0.amount.isZero })
            #expect(postings.last?.accountName == "revenues:gain")
            #expect(postings.last?.amount.quantity == -36)
        }
    }

    /// An entry off balance beside its elided gain is read and reported, not
    /// refused, and so it is once written back or encoded.
    @Test
    func `an unbalanced entry eliding its gain loads and is reported`() throws {
        let (journal, ledger) = try #require(try Self.read("lot-gain-elided-unbalanced-sale"))
        #expect(ledger.checkLots().map(\.kind) == [.wrongGain])
        let rebuilt = try Self.rebuilt(journal, from: journal.transactions)
        let written = try JournalParser().parse(JournalSerializer().serialize(rebuilt))
        let decoded = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
        for copy in [rebuilt, written, decoded] {
            #expect(Ledger(journal: copy).checkLots().map(\.kind) == [.wrongGain])
        }
    }

    /// A posting keeps the mark of an elided gain when an app reuses it, and
    /// the mark excuses nothing in an entry that disposes of no lot.
    @Test
    func `an elided gain reused beside no disposal has to balance`() throws {
        let (journal, _) = try #require(try Self.read("lot-gain-elided-unbalanced-sale"))
        let sale = try #require(journal.transactions.last)
        let gain = try #require(sale.postings.first { $0.isElidedGain })
        let cash = Posting(accountName: "assets:cash", amount: Amount(quantity: 10, commodity: "$"))
        for lots in [nil, journal] {
            #expect(throws: LedgerError.unbalancedTransaction(commodity: "$", imbalance: 10)) {
                try Transaction(date: sale.date, description: "x", postings: [cash, gain], balancedIn: lots)
            }
        }
    }

    // MARK: - Helpers

    /// The journal `name` and its ledger, or `nil` for one the parser
    /// refuses or one that includes another file, which a text alone cannot
    /// write.
    static func read(_ name: String) throws -> (Journal, Ledger)? {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Conformance/\(name).journal")
        let text = try String(contentsOf: url, encoding: .utf8)
        guard !text.contains("include "), let journal = try? JournalParser().parse(text) else { return nil }
        return (journal, Ledger(journal: journal))
    }

    /// `journal` with each of its entries rebuilt through `Transaction.init`
    /// from the postings `entries` give it, by id.
    static func rebuilt(_ journal: Journal, from entries: [Transaction]) throws -> Journal {
        let postings = Dictionary(entries.map { ($0.id, $0.postings) }, uniquingKeysWith: { first, _ in first })
        var rebuilt = journal
        rebuilt.items = try journal.items.map { item in
            guard case let .transaction(entry) = item, let postings = postings[entry.id] else { return item }
            return try .transaction(Transaction(
                id: entry.id, date: entry.date, auxDate: entry.auxDate, status: entry.status, code: entry.code,
                description: entry.description + " #rebuilt", postings: postings, comment: entry.comment,
                leadingComments: entry.leadingComments, balancedIn: journal,
            ))
        }
        return rebuilt
    }

    /// Expects `journal`, as it is and as it is written and read back, to
    /// read as `ledger` does.
    static func expectSameReading(of journal: Journal, as ledger: Ledger, _ name: String) throws {
        let text = JournalSerializer().serialize(journal)
        let readings = try [
            ("in memory", Ledger(journal: journal)), ("read back", Ledger(journal: JournalParser().parse(text))),
        ]
        for (when, reading) in readings {
            let renamed = { (lines: [String]) in lines.map { $0.replacingOccurrences(of: " #rebuilt", with: "") } }
            let (after, before) = (
                renamed(HledgerConformanceTests.render(reading.transactions(), in: reading.journal)),
                HledgerConformanceTests.render(ledger.transactions(), in: ledger.journal),
            )
            #expect(after == before, "\(name) \(when): \(after.difference(from: before).map { "\($0)" })\n\(text)")
            #expect(HledgerConformanceTests.renderBalances(reading) == HledgerConformanceTests.renderBalances(ledger))
            #expect(HledgerConformanceTests.renderLots(reading) == HledgerConformanceTests.renderLots(ledger))
            #expect(reading.checkLots().map(\.kind) == ledger.checkLots().map(\.kind), "\(name) \(when)")
        }
    }

    /// A balance assignment with a cost that sells two lots, which hledger
    /// 2.0 reads as one posting of the units it takes, its `4 ABC @ $70`
    /// dropped.
    static let soldByAssignment = "commodity ABC  ; lots:\n\n"
        + "2026-01-10 buy\n    assets:stocks      5 ABC @ $50\n    assets:cash\n\n"
        + "2026-01-20 buy\n    assets:stocks      5 ABC @ $60\n    assets:cash\n\n"
        + "2026-02-01 Sold\n    assets:stocks      = 4 ABC @ $70\n    assets:cash        $420\n"
        + "    expenses:other\n"

    /// The amount a line of several keeps, `= 4 ABC @ $70` taking two lots,
    /// is written back with the line's other amounts once, even with a
    /// posting an edit puts between its pieces.
    @Test
    func `a line kept as one posting is written back once around an inserted posting`() throws {
        let ledger = try Ledger(journal: JournalParser().parse(Self.soldByAssignment))
        var postings = try #require(ledger.transactions().last).postings
        #expect(postings.prefix(2).map(\.lotType) == [.dispose, .dispose])
        #expect(!postings.contains { $0.amount == Amount(quantity: 4, commodity: "ABC") })
        postings.insert(Posting(accountName: "assets:note", amount: Amount(quantity: 0, commodity: "ABC")), at: 1)
        let written = Transaction.written(postings)
        #expect(written.count { $0.amount == Amount(quantity: 4, commodity: "ABC") } == 1)
        #expect(written.count { $0.accountName == "assets:note" } == 1)
    }

    /// The same entry renamed through `LedgerManager` writes its assignment
    /// line as the file wrote it, and reads back the same.
    @Test
    func `a renamed sale by assignment writes its assignment line again`() throws {
        let journal = try JournalParser().parse(Self.soldByAssignment)
        let manager = try LedgerManager(store: InMemoryLedgerStore(ledger: Ledger(journal: journal)))
        let sold = try #require(Ledger(journal: manager.currentJournal).transactions().last)
        let renamed = try Transaction(
            id: sold.id, date: sold.date, description: "Sold, renamed", postings: sold.postings,
            balancedIn: manager.currentJournal,
        )
        #expect(try manager.replace(.transaction(sold), with: .transaction(renamed)))
        let written = JournalSerializer().serialize(manager.currentJournal)
        let lines = written.split(separator: "\n").map { $0.split(separator: " ").joined(separator: " ") }
        #expect(lines.contains("assets:stocks = 4 ABC @ $70"), "\(written)")
        let reread = try JournalParser().parse(written)
        #expect(reread.transactions.last?.postings == journal.transactions.last?.postings)
        #expect(Ledger(journal: reread).checkLots().isEmpty)
    }

    /// A `{{TOTAL}}` lot on no units is read as the cost of one unit, as
    /// hledger 2.0 reads it. Rebuilt, it is written as the file wrote it,
    /// and per unit once its units are gone, never as the cost times zero.
    @Test
    func `a total cost on no units is not written as nothing`() throws {
        let write = { (text: String, quantity: Decimal?) in
            let entry = try #require(JournalParser().parse(text).transactions.first)
            var postings = entry.postings
            if let quantity {
                postings[0].amount = Amount(quantity: quantity, commodity: "AAPL")
                postings[1].amount = Amount(quantity: 0, commodity: "$", commodityIsPrefix: true)
            }
            let rebuilt = try Transaction(date: entry.date, description: "y", postings: postings)
            return JournalSerializer().serialize(Journal(items: [.transaction(rebuilt)]))
        }
        let zero = try write("2024-01-01 x\n    a  0 AAPL {{$500}}\n    b\n", nil)
        #expect(zero.contains("0 AAPL {{$500}}"))
        let emptied = try write("2024-01-01 x\n    a  10 AAPL {{$500}}\n    b  $-500\n", 0)
        #expect(emptied.contains("0 AAPL {$50.00}"))
    }

    /// hledger 2.0 names a lot by its cost at the places the `@` price that
    /// bought it was written with, so the `@ $50` below stays `@ $50` in a
    /// file that writes cents everywhere else: padded to `@ $50.00` it
    /// opens a lot `{$50.01}` no longer names by rounding, and the sale
    /// takes the other one, in hledger as here.
    @Test
    func `a rebuilt purchase writes its price at the places the file wrote it with`() throws {
        let text = "commodity ABC  ; lots:\n\n2026-01-08 buy\n    assets:a    2 ABC @ $50\n"
            + "    assets:cash  $-100.00\n"
        let journal = try JournalParser().parse(text)
        let written = try JournalSerializer().serialize(Self.rebuilt(journal, from: journal.transactions))
        #expect(written.contains("  2 ABC @ $50\n"))

        // JSON written before the places were kept decodes, and such a
        // price is written in its commodity's style, as one built in code.
        let posting = try #require(journal.transactions.first?.postings.first)
        #expect(posting.priceDigits == 0)
        let data = try JSONEncoder().encode(posting)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object.removeValue(forKey: "priceDigits") as? Int == 0)
        let old = try JSONDecoder().decode(Posting.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.priceDigits == nil)
        #expect(try JSONDecoder().decode(Posting.self, from: data) == posting)
    }
}
