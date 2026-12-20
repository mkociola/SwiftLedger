@testable import SwiftLedger
import Testing

/// hledger 2.0 takes one `;` off a comment, the marker opening it, and reads
/// a `;` after that as text: written straight before a tag's name, it becomes
/// part of the name, so `; ;type: A` declares a tag named `;type` and no
/// type. Every expectation here is what hledger 2.0 printed for the same
/// lines, with `tags`, `accounts --types` and `balance --flat -N --lots`.
@Suite("a semicolon opening comment text") struct CommentSemicolonTagTests {
    private static let entry = "2026-01-01 x\n    expenses:jar  $1\n    b\n"

    @Test(arguments: ["account expenses:jar  ; ;type: A\n", "account expenses:jar\n    ; ;type: A\n"])
    func `declares no account type`(declaration: String) throws {
        let ledger = try Ledger(journal: JournalParser().parse(declaration + "\n" + Self.entry))
        #expect(ledger.detailedType(of: "expenses:jar") == .expense)
    }

    /// The marker of an indented comment line is still taken off.
    @Test
    func `an indented line's own marker still opens its tags`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("account expenses:jar\n    ; type: A\n"))
        #expect(ledger.detailedType(of: "expenses:jar") == .asset)
    }

    /// A tag hledger does not read as `type:` is not checked either, so a
    /// value naming no type does not refuse the file.
    @Test(arguments: ["account jar  ; ;type: Z\n", "account jar\n    ; ;type: Z\n"])
    func `an unread type tag refuses nothing`(declaration: String) {
        #expect(throws: Never.self) { try JournalParser().parse(declaration) }
    }

    @Test
    func `declares no account alias`() throws {
        let journal = try JournalParser().parse("account expenses:jar  ; ;alias: j\n\n2026-01-01 x\n    j  $1\n    b\n")
        #expect(journal.transactions.first?.postings.first?.accountName == "j")
    }

    @Test(arguments: ["commodity ABC  ; ;lots:\n", "commodity ABC\n    ; ;lots:\n"])
    func `declares no commodity lots`(declaration: String) throws {
        let journal = try JournalParser().parse(declaration)
        #expect(AccountDeclarations(journal: journal).commodityLots["ABC"] == nil)
    }

    @Test(arguments: ["    expenses:jar  $1  ; ;pt:\n    b\n", "    expenses:jar  $1\n    ; ;pt:\n    b\n"])
    func `a posting's tag keeps the semicolon in its name`(postings: String) throws {
        let ledger = try Ledger(journal: JournalParser().parse("2026-01-01 x\n" + postings))
        let names = ledger.queryPostings().flatMap { $0.flatMap { $0.tags.map(\.name) } }
        #expect(names.contains(";pt"))
        #expect(!names.contains("pt"))
    }

    /// A comment whose only `type:` tag sits behind a `;` declares no type,
    /// so a type set in code still goes in front of it.
    @Test
    func `a type set in code goes in front of a tag behind a semicolon`() throws {
        let directive = try AccountDirective(name: "jar", type: .liability, comment: ";type: L")
        #expect(directive.comment == "type: L, ;type: L")
        #expect(directive.type == .liability)
        let text = JournalSerializer().serialize(Journal(items: [.accountDirective(directive)]))
        let ledger = try Ledger(journal: JournalParser().parse(text + "\n"))
        #expect(ledger.detailedType(of: "jar") == .liability)
    }
}
