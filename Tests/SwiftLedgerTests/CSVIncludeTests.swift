import Foundation
@testable import SwiftLedger
import Testing

/// An `include` of CSV data reads the entries its rules file generates into
/// the included journal, as hledger 2.0 does (issue #153). They are read
/// only: no journal file holds them as text, so `LedgerManager` refuses to
/// change them and a save never writes the CSV or its rules. Nothing a rules
/// file names is ever run, and every file is read through the parser's read
/// closure. What hledger makes of each rule is pinned by the `csv-`
/// conformance journals; these tests cover what hledger has no say in.
@Suite("CSV data an include line reads") struct CSVIncludeTests {
    static let rules = "fields date, description, amount\naccount1 assets:bank\naccount2 expenses:food\n"
    static let csv = "2024-01-02,Bakery,-4.50\n"
    static let entry = "2024-01-01 Opening\n    assets:bank  100\n    equity\n"

    static func files(_ extra: [String: String] = [:]) throws -> JournalFiles {
        try JournalFiles(
            ["top.journal": entry + "\ninclude bank.csv\n", "bank.csv": csv, "bank.csv.rules": rules]
                .merging(extra) { _, new in new },
        )
    }

    static func manager(_ files: JournalFiles) throws -> LedgerManager {
        try LedgerManager(store: PlainTextJournalStore(url: files.url("top.journal")))
    }

    static func bakery(in journal: Journal) throws -> Transaction {
        try #require(journal.transactions.first { $0.description == "Bakery" })
    }

    @Test
    func `the generated entries sit in the included journal, marked as generated`() throws {
        let files = try Self.files()
        defer { files.remove() }
        let journal = try files.parse("top.journal")
        let bakery = try Self.bakery(in: journal)
        let opening = try #require(journal.transactions.first)
        #expect(journal.isGenerated(.transaction(bakery)))
        #expect(!journal.isGenerated(.transaction(opening)))
        let origin = try #require(journal.file(holding: .transaction(bakery)))
        #expect(origin.file == files.url("bank.csv"))
        #expect(origin.csvRules == files.url("bank.csv.rules"))
        #expect(bakery.sourceText == nil)
        #expect(Ledger(journal: journal).balance(for: "assets:bank") == [Amount(quantity: 95.5, commodity: "")])
    }

    @Test
    func `the manager refuses to change a generated entry and writes nothing`() throws {
        let files = try Self.files()
        defer { files.remove() }
        let manager = try Self.manager(files)
        let bakery = try Self.bakery(in: manager.currentJournal)
        let top = try files.read("top.journal")
        let refusals: [() throws -> Void] = [
            { _ = try manager.remove(.transaction(bakery)) },
            { _ = try manager.replace(.transaction(bakery), with: .comment("; gone")) },
        ]
        for refusal in refusals {
            let error = try #require(throws: LedgerError.self) { try refusal() }
            #expect(error == .generatedEntry(files.url("bank.csv").path))
        }
        #expect(try files.read("top.journal") == top)
        #expect(try files.read("bank.csv") == Self.csv)
        #expect(manager.currentJournal.transactions.count == 2)
    }

    @Test
    func `a save writes the include line and never the CSV or its rules`() throws {
        let files = try Self.files()
        defer { files.remove() }
        let manager = try Self.manager(files)
        try manager.add(.directive("alias expenses:food = expenses:groceries"))
        try manager.add(.comment("; checked"))
        #expect(try files.read("top.journal").contains("include bank.csv\n"))
        #expect(try files.read("bank.csv") == Self.csv)
        #expect(try files.read("bank.csv.rules") == Self.rules)
        // The alias, added before the include line is read again, books the
        // generated postings as it books a journal's.
        let bakery = try Self.bakery(in: manager.currentJournal)
        #expect(bakery.postings.map(\.accountName) == ["assets:bank", "expenses:food"])
        try manager.reload()
        #expect(manager.currentJournal.transactions.map(\.description) == ["Opening", "Bakery"])
    }

    /// A comment field holding a line break, and an account written with a
    /// leading `*`, are kept as hledger keeps them; neither can be written
    /// on a journal line.
    static let unwritable = [
        "bank.csv": "2024-01-02,Bakery,-4.50,\"two\nlines\",expenses:food\n2024-01-03,Mill,-1,,* expenses:x\n",
        "bank.csv.rules": "fields date, description, amount, comment, account2\naccount1 assets:bank\n",
    ]

    @Test
    func `a generated entry no journal line can write is refused where a manager would write it`() throws {
        let files = try Self.files(Self.unwritable.merging(["other.journal": ""]) { _, new in new })
        defer { files.remove() }
        let generated = try files.parse("top.journal").transactions.filter { $0.description != "Opening" }
        #expect(generated.count == 2)
        let manager = try LedgerManager(store: PlainTextJournalStore(url: files.url("other.journal")))
        for entry in generated {
            #expect(throws: LedgerError.self) { try manager.add(.transaction(entry)) }
        }
        #expect(try files.read("other.journal") == "")
    }

    @Test
    func `a journal holding such an entry decodes as it encoded`() throws {
        let files = try Self.files(Self.unwritable)
        defer { files.remove() }
        let journal = try files.parse("top.journal")
        let decoded = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
        #expect(decoded.transactions == journal.transactions)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(journal.transactions[0]))
        #expect((plain as? [String: Any])?["unwritable"] == nil)
    }

    @Test
    func `a generated entry's posting dates decode as CSV data dates them, not as its comments do`() throws {
        let files = try Self.files([
            "bank.csv": "2024-01-02,Bakery,-4.50,[2024-02-02=2024-03-03]\n2024-01-03,Cafe,-2.00,[02-05]\n",
            "bank.csv.rules": "fields date, description, amount, note\naccount1 assets:bank\n"
                + "account2 expenses:food\ncomment1 %note\n",
        ])
        defer { files.remove() }
        let journal = try files.parse("top.journal")
        let generated = journal.transactions.filter { $0.description != "Opening" }
        #expect(generated.flatMap(\.postings).allSatisfy { $0.date2 == nil })
        #expect(generated.last?.postings.first?.date == nil)
        let decoded = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
        let (before, after) = (journal.transactions.flatMap(\.postings), decoded.transactions.flatMap(\.postings))
        #expect(decoded.transactions == journal.transactions)
        #expect(after.map(\.date) == before.map(\.date))
        #expect(after.map(\.date2) == before.map(\.date2))
    }

    @Test(arguments: [
        "source | cat bank.csv", "source ./bank.csv | sort", "archive | rm bank.csv", "archive ./old | gzip",
    ])
    func `a rules file naming a command is refused and nothing is run`(rule: String) throws {
        let files = try JournalFiles([
            "top.journal": "include bank.rules\n",
            "bank.rules": "source ./bank.csv\n" + rule + "\n" + Self.rules,
            "bank.csv": Self.csv,
        ])
        defer { files.remove() }
        let error = try #require(throws: LedgerError.self) { try files.parse("top.journal") }
        guard case let .inJournal(1, nil, .inIncludedFile(path, .parseError(line, message))) = error else {
            Issue.record("expected the rules file refused at its line, got \(error)")
            return
        }
        #expect(path == files.url("bank.rules").path)
        #expect(line == 2)
        #expect(message.contains("never runs"))
        #expect(try files.read("bank.csv") == Self.csv)
    }

    @Test
    func `every file is read through the read closure, and only those the rules name`() throws {
        let files = try JournalFiles([
            "top.journal": "include import/bank.rules\n",
            "import/bank.rules": "include common.rules\nsource ./bank.csv\n",
            "import/common.rules": Self.rules,
            "import/bank.csv": Self.csv,
            "import/other.csv": Self.csv,
        ])
        defer { files.remove() }
        var read: [String] = []
        let journal = try JournalParser().parse(fileAt: files.url("top.journal")) { url in
            read.append(url.standardizedFileURL.path)
            return try Data(contentsOf: url)
        }
        #expect(journal.transactions.map(\.description) == ["Bakery"])
        #expect(read == ["top.journal", "import/bank.rules", "import/common.rules", "import/bank.csv"]
            .map { files.url($0).path })
    }

    @Test
    func `a CSV file without its rules file is refused as unreadable`() throws {
        let files = try JournalFiles(["top.journal": "include bank.csv\n", "bank.csv": Self.csv])
        defer { files.remove() }
        let error = try #require(throws: LedgerError.self) { try files.parse("top.journal") }
        guard case .unreadableInclude = error.withoutLocation else {
            Issue.record("expected unreadableInclude, got \(error)")
            return
        }
    }

    @Test
    func `an error in a rule names the rules file and its line`() throws {
        let files = try Self.files(["bank.csv.rules": Self.rules + "account assets:cash\n"])
        defer { files.remove() }
        let error = try #require(throws: LedgerError.self) { try files.parse("top.journal") }
        guard case let .inJournal(5, nil, .inIncludedFile(path, .parseError(4, _))) = error else {
            Issue.record("expected line 4 of the rules refused, got \(error)")
            return
        }
        #expect(path == files.url("bank.csv.rules").path)
    }

    @Test
    func `an error in a record names the CSV file, its line and the record`() throws {
        let files = try Self.files(["bank.csv": Self.csv + "2024-01-03,Lopsided,abc\n"])
        defer { files.remove() }
        let error = try #require(throws: LedgerError.self) { try files.parse("top.journal") }
        guard case let .inJournal(5, nil, .inIncludedFile(path, .inJournal(2, record, _))) = error else {
            Issue.record("expected line 2 of the CSV refused, got \(error)")
            return
        }
        #expect(path == files.url("bank.csv").path)
        #expect(record == "2024-01-03,Lopsided,abc")
    }
}
