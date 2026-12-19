import Foundation
@testable import SwiftLedger
import Testing

/// The corners of hledger 2.0's account typing its manual leaves out, each
/// expectation what `hledger accounts --types` printed for the same lines.
@Suite("account type ranks and spellings") struct AccountTypeRankTests {
    private static func ledger(_ text: String) throws -> Ledger {
        try Ledger(journal: JournalParser().parse(text))
    }

    /// Two declarations of one account keep the type that comes later in
    /// `A L E R X C V G U M`, in either line order, so the account cannot
    /// move between balance sheet groups by which line is written last.
    @Test(arguments: [("L A", .liability), ("A L", .liability), ("X L", .expense), ("U M", .imbalance)]
        as [(String, DetailedAccountType)])
    func `a redeclared account keeps the higher ranked type`(codes: String, type: DetailedAccountType) throws {
        let text = codes.split(separator: " ").map { "account foo  ; type:\($0)\n" }.joined()
        #expect(try Self.ledger(text).detailedType(of: "foo") == type)
    }

    /// A declared subtype stops its name pattern only while no account
    /// declares the base type above it, a declaration a higher ranked one
    /// overrides included.
    @Test
    func `a declared subtype stops inference only without its base type`() throws {
        let names = "account assets:bank\naccount equity:conversion\naccount income:gains\n"
        let alone = try Self.ledger("account a  ; type:C\naccount v  ; type:V\naccount g  ; type:G\n" + names)
        #expect(alone.detailedType(of: "assets:bank") == .asset)
        #expect(alone.detailedType(of: "equity:conversion") == .equity)
        #expect(alone.detailedType(of: "income:gains") == .revenue)
        let withBase = try Self.ledger("""
        account revenues  ; type: R
        account revenues:gain  ; type: G
        account a  ; type:C
        account b  ; type:A
        account c  ; type:V
        account c  ; type:E
        \(names)
        """)
        #expect(withBase.detailedType(of: "assets:bank") == .cash)
        #expect(withBase.detailedType(of: "equity:conversion") == .conversion)
        #expect(withBase.detailedType(of: "income:gains") == .gain)
    }

    @Test(arguments: [
        ("Unrealized", .unrealisedGain), ("unrealised", .unrealisedGain), ("UnrealizedGain", .unrealisedGain),
        ("Unrealised-Gain", .unrealisedGain), ("unrealized-gain", .unrealisedGain), ("Gains", .gain),
    ] as [(String, DetailedAccountType)])
    func `type tags read hledger's other spellings`(spelling: String, type: DetailedAccountType) throws {
        #expect(try Self.ledger("account foo  ; type:\(spelling)\n").detailedType(of: "foo") == type)
    }

    @Test(arguments: ["Loss", "Assets", "Revenues", "Trading", "Conversions", "UnrealisedGains"])
    func `type tags hledger refuses still refuse the file`(spelling: String) {
        #expect(throws: LedgerError.self) { try JournalParser().parse("account foo  ; type:\(spelling)\n") }
    }

    /// hledger 2.0 types `equity:trades` as Conversion but the plural
    /// `equity:tradings` and `equity:conversions` as plain Equity.
    @Test
    func `the conversion pattern follows the binary`() throws {
        let names = ["equity:trade", "equity:trades", "equity:trading", "equity:tradings", "equity:conversion",
                     "equity:conversions", "equity:conversions:x"]
        let ledger = try Self.ledger(names.map { "account \($0)\n" }.joined())
        let types = ledger.detailedTypes(of: names)
        #expect(types == [
            "equity:trade": .conversion, "equity:trades": .conversion, "equity:trading": .conversion,
            "equity:tradings": .equity, "equity:conversion": .conversion, "equity:conversions": .equity,
            "equity:conversions:x": .equity,
        ])
    }

    @Test
    func `detailed types leave out an account with none`() throws {
        let ledger = try Self.ledger("account mydebts\naccount assets:x\n")
        #expect(ledger.detailedTypes(of: ["mydebts", "assets:x"]) == ["assets:x": .asset])
    }
}
