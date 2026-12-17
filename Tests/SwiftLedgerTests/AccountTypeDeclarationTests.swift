import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 types an account by the `type:` tag on its `account` line, or
/// on a comment line straight under it, then by its nearest typed parent,
/// then by its name, and stops inferring a subtype from names once any
/// account declares that subtype (issue #151). Every expectation here is what
/// `hledger accounts --types` printed for the same lines.
@Suite("account type declarations") struct AccountTypeDeclarationTests {
    private static func types(_ text: String) throws -> [String: DetailedAccountType?] {
        let ledger = try Ledger(journal: JournalParser().parse(text))
        return Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.name, ledger.detailedType(of: $0.name)) })
    }

    @Test
    func `names type an account by hledger 2.0's patterns`() throws {
        let names = [
            "assets:bank:y", "asset:x:checking", "assets:savings:z", "ASSETS", "debt:z", "mydebts", "equities",
            "incomes", "revenue:capital gains", "revenues:loss", "equity:trades", "equity:unrealized",
            "equity:imbalance", "expense",
        ]
        let types = try Self.types(names.map { "account \($0)\n" }.joined())
        let expected: [String: DetailedAccountType?] = [
            "assets:bank:y": .cash, "asset:x:checking": .cash, "assets:savings:z": .cash, "ASSETS": .asset,
            "debt:z": .liability, "mydebts": nil, "equities": nil, "incomes": .revenue,
            "revenue:capital gains": .gain, "revenues:loss": .gain, "equity:trades": .conversion,
            "equity:unrealized": .unrealisedGain, "equity:imbalance": .imbalance, "expense": .expense,
        ]
        for (name, type) in expected {
            #expect(types[name] == type, "\(name)")
        }
    }

    /// A tag spells the type by its letter or its long name, in any case, on
    /// the line or on a comment line under it, and subaccounts inherit it.
    /// Within one declaration the first tag counts; a later declaration of
    /// the same account, even below the entries, overrides an earlier one.
    @Test
    func `type tags declare a type that subaccounts inherit`() throws {
        let types = try Self.types("""
        account foo  ; type: L
        account foo:bar
        account foo:bar:baz  ; note, type:cash
        account qux
          ; type: x
        account one  ; type: A, type: L
        account two  ; type: A
        account two  ; type: Expense

        2026-01-01 Entry
            three:sub  $1
            foo:new
        account three  ; type: UnrealisedGain

        """)
        #expect(types["foo:bar"] == .liability)
        #expect(types["foo:new"] == .liability)
        #expect(types["foo:bar:baz"] == .cash)
        #expect(types["qux"] == .expense)
        #expect(types["one"] == .asset)
        #expect(types["two"] == .expense)
        #expect(types["three:sub"] == .unrealisedGain)
    }

    /// A subdirective or a line of spaces ends the comment lines hledger
    /// reads a tag from, so the tag below it declares nothing, and is not
    /// even checked.
    @Test
    func `only the comment lines straight under the declaration are read`() throws {
        let types = try Self.types("account foo\n  alias x\n  ; type: zz\naccount bar\n   \n  ; type: L\n")
        #expect(types["foo"] == .some(nil))
        #expect(types["bar"] == .some(nil))
    }

    /// Declaring one cash account stops hledger inferring cash from names, so
    /// `assets:bank` falls back to the asset pattern. Declaring a base type
    /// stops nothing.
    @Test
    func `a declared subtype is no longer inferred`() throws {
        let types = try Self.types("account x  ; type: C\naccount assets:bank\naccount equity:trades\n")
        #expect(types["assets:bank"] == .asset)
        #expect(types["equity:trades"] == .conversion)
        let base = try Self.types("account x  ; type: A\naccount assets:bank\n")
        #expect(base["assets:bank"] == .cash)
    }

    /// A tag that names no type refuses the file at its declaration, as
    /// hledger refuses it, whether it is on the line or under it; only the
    /// first `type:` tag is read, so a later bad one is no error.
    @Test(arguments: ["account foo  ; type: zz", "account foo\n  ; type: A L", "account foo  ; type:"])
    func `a type tag naming no type refuses the file`(text: String) {
        #expect { try JournalParser().parse(text + "\n") } throws: { ($0 as? LedgerError)?.line == 1 }
        #expect(throws: Never.self) { try JournalParser().parse("account foo  ; type: A, type: zz\n") }
    }

    /// Reports group by the base type, so a cash account is on the balance
    /// sheet's asset side and a declared liability with an asset's name is
    /// on the liability side.
    @Test
    func `reports group accounts by their declared types`() throws {
        let ledger = try Ledger(journal: JournalParser().parse("""
        account savings jar  ; type: C
        account assets:loan  ; type: L

        2026-01-01 Entry
            savings jar   $5
            assets:loan  $-5

        """))
        let sheet = try BalanceSheet(ledger: ledger, asOf: JournalDate(year: 2026, month: 2, day: 1))
        #expect(sheet.assets.map(\.account.name) == ["savings jar"])
        #expect(sheet.liabilities.map(\.account.name) == ["assets:loan"])
    }

    /// A type a caller sets in code still types the account, and the tags in
    /// the comment it carries are read beside it.
    @Test
    func `a type set in code still types the account`() throws {
        var ledger = Ledger()
        try ledger.add(.accountDirective(AccountDirective(name: "jar", type: .asset, comment: "type: L")))
        #expect(ledger.detailedType(of: "jar:coins") == .asset)
        #expect(ledger.accounts.first?.type == .asset)
    }
}
