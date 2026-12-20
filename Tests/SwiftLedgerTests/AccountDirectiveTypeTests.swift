import Foundation
@testable import SwiftLedger
import Testing

/// A type set on an `AccountDirective` in code is kept in its comment, as the
/// `type:` tag hledger 2.0 reads it from, so that the line written for it
/// types the account the same once the file is read back (issue #165).
@Suite("account directive types") struct AccountDirectiveTypeTests {
    /// The path the report took: a typed directive handed to the manager,
    /// which reads back the file it writes. The value read back is the one
    /// added, so removing the one added still finds it.
    @Test
    func `a type set in code is written to the file and types the account`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).ledger")
        defer { try? FileManager.default.removeItem(at: url) }
        try "".write(to: url, atomically: true, encoding: .utf8)
        let manager = try LedgerManager(store: PlainTextJournalStore(url: url))
        let directive = try AccountDirective(name: "Spending:Food", type: .expense)

        try manager.add(.accountDirective(directive))
        #expect(try String(contentsOf: url, encoding: .utf8) == "account Spending:Food  ; type: X\n")
        #expect(manager.accounts().first { $0.name == "Spending:Food" }?.type == .expense)
        #expect(try manager.remove(.accountDirective(directive)))
        #expect(try String(contentsOf: url, encoding: .utf8) == "")
    }

    @Test
    func `the tag goes in front of the comment`() throws {
        let directive = try AccountDirective(name: "jar", type: .asset, comment: "coins")
        #expect(directive.comment == "type: A, coins")
        #expect(directive.type == .asset)
    }

    /// An empty comment is written as a line with nothing after its `;`, and
    /// with a type it is the tag alone, which reads back as the value added.
    /// A document 2.0.0 encoded with a type and an empty comment decodes the
    /// same way.
    @Test
    func `an empty comment becomes the tag alone`() throws {
        let directive = try AccountDirective(name: "jar", type: .asset, comment: "")
        #expect(directive.comment == "type: A")
        let text = JournalSerializer().serialize(Journal(items: [.accountDirective(directive)]))
        #expect(try JournalParser().parse(text + "\n").accountDirective(named: "jar") == directive)
        let document = Data(#"{"name":"jar","type":"asset","comment":""}"#.utf8)
        #expect(try JSONDecoder().decode(AccountDirective.self, from: document) == directive)
    }

    /// The comment the caller gives is held to the rules whether or not a
    /// tag goes in front of it, so a space opening it is refused either way.
    @Test(arguments: [AccountType.asset, nil])
    func `a comment opening with a space is refused with or without a type`(type: AccountType?) {
        #expect(throws: LedgerError.self) { try AccountDirective(name: "jar", type: type, comment: " note") }
    }

    /// hledger 2.0 reads the first `type:` tag of a declaration, so the coded
    /// type is put in front of a tag that disagrees with it.
    @Test
    func `a type set in code wins over a tag that disagrees`() throws {
        let directive = try AccountDirective(name: "jar", type: .asset, comment: "type: L")
        #expect(directive.comment == "type: A, type: L")
        #expect(directive.type == .asset)
    }

    /// A tag naming the type, or a subtype of it, already says what the
    /// caller asked for, and the comment is left as it is.
    @Test(arguments: ["type: A", "type: Cash, coins"])
    func `a tag that agrees is left alone`(comment: String) throws {
        let directive = try AccountDirective(name: "jar", type: .asset, comment: comment)
        #expect(directive.comment == comment)
        #expect(directive.type == .asset)
    }

    /// hledger has no code for an unclassified account, so nothing is
    /// written for one and the directive declares no type.
    @Test
    func `an unclassified type writes nothing`() throws {
        let directive = try AccountDirective(name: "jar", type: .unclassified, comment: "coins")
        #expect(directive.comment == "coins")
        #expect(directive.type == nil)
    }

    @Test
    func `a parsed directive reports the type its tag declares`() throws {
        let journal = try JournalParser().parse("account jar  ; type: C, coins\naccount pot  ; coins\n")
        #expect(journal.accountDirective(named: "jar")?.type == .asset)
        #expect(journal.accountDirective(named: "pot")?.type == nil)
    }

    /// hledger 2.0 does not take a `;` opening an `account` line's comment
    /// as a second comment marker: `account jar  ; type: A, ;alias: jar`
    /// declares a tag named `;alias`, and no alias. The tag put in front of
    /// such a comment leaves it read the same way.
    @Test
    func `a semicolon after the tag stays part of the next tag's name`() throws {
        let directive = try AccountDirective(name: "jar", type: .asset, comment: ";alias: jar")
        #expect(directive.comment == "type: A, ;alias: jar")
        #expect(try Tag.all(in: #require(directive.comment)).map(\.name) == ["type", ";alias"])
    }

    /// The encoded comment carries the tag already, so decoding it adds no
    /// second one, and the decoded directive is the one encoded.
    @Test
    func `a decoded directive is the one encoded`() throws {
        let directive = try AccountDirective(name: "jar", type: .expense, comment: "coins")
        let decoded = try JSONDecoder().decode(AccountDirective.self, from: JSONEncoder().encode(directive))
        #expect(decoded == directive)
    }
}
