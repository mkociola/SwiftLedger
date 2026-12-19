import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 groups the digits of a number with an underscore, an
/// apostrophe or one space as well as with whichever of `.` and `,` does not
/// divide, and the three never divide (issue #151). The conformance journals
/// `amount-group-mark*` pin what hledger reads; this suite pins what a
/// rebuilt amount and a stored format do with the mark.
@Suite("digit group marks") struct DigitGroupMarkTests {
    private func value(_ raw: String) throws -> Decimal {
        try JournalParser().parseAmount(raw, lineNumber: 1).quantity
    }

    @Test
    func `an underscore, an apostrophe or a space between digits groups them`() throws {
        #expect(try value("1_000_000.00") == 1_000_000)
        #expect(try value("CHF 1'000'000.00") == 1_000_000)
        #expect(try value("1 000 000.00 EUR") == 1_000_000)
        #expect(try value("$1 000") == 1000)
        #expect(try value("1 000,50 EUR") == Decimal(string: "1000.5"))
        #expect(try value("1_000,000 EUR") == 1000)
        #expect(try JournalParser().parseAmount("E'1'000", lineNumber: 1).commodity == "E'")
    }

    /// A mark that only groups cannot divide, and two of them cannot group
    /// one number together.
    @Test(arguments: ["1.000_1 EUR", "1,000 000 EUR", "1_000'000 EUR", "1 000_000", "1  000 EUR", "_1000 EUR"])
    func `a mark that only groups where it would have to divide is refused`(raw: String) throws {
        #expect(throws: LedgerError.self) { try JournalParser().parseAmount(raw, lineNumber: 1) }
    }

    /// A rebuilt amount is written with the group mark the file writes the
    /// commodity with, and a mark that only groups keeps a single group,
    /// which has no other reading.
    @Test(arguments: [
        ("1_000.00 EUR", "1_234_567.00 EUR", "1_000.00 EUR"), ("1 000 EUR", "1 234 567 EUR", "1 000 EUR"),
    ])
    func `a rebuilt amount keeps the file's group mark`(written: String, rebuilt: String, thousand: String) throws {
        let journal = try JournalParser().parse("2024-01-01 x\n    a    \(written)\n    b\n")
        let format = try #require(journal.commodityFormats["EUR"])
        let digits = format.render(1_234_567)
        #expect(rebuilt == "\(digits) EUR")
        #expect(thousand == "\(format.render(1000)) EUR")
    }

    /// `commodity CHF 1'000.00` states the apostrophe for francs, whatever the
    /// amounts show, as hledger writes them by it.
    @Test
    func `a declared group mark is the one a rebuilt amount gets`() throws {
        let journal = try JournalParser().parse("commodity CHF 1'000.00\n\n2024-01-01 x\n    a    CHF 1000000\n    b\n")
        #expect(journal.commodityFormats["CHF"]?.render(1_000_000) == "1'000'000.00")
    }

    /// The group mark is stored now, and a payload from before it was
    /// carries none: it decodes to the counterpart of the decimal mark, the
    /// only mark those versions wrote. A mark that can divide is never
    /// stored, so the two marks cannot be the same character.
    @Test
    func `the group mark is coded and never the decimal mark`() throws {
        let old = Data(#"{"fractionDigits":2,"maxFractionDigits":2,"groupsThousands":true,"#.utf8)
            + Data(#""signPrecedesCommodity":true,"decimalMark":","}"#.utf8)
        #expect(try JSONDecoder().decode(CommodityFormat.self, from: old).groupMark == ".")

        let swiss = CommodityFormat(fractionDigits: 2, groupsThousands: true, groupMark: "'")
        let decoded = try JSONDecoder().decode(CommodityFormat.self, from: JSONEncoder().encode(swiss))
        #expect(decoded == swiss)
        #expect(decoded.render(1_000_000) == "1'000'000.00")

        var clash = CommodityFormat(decimalMark: ",")
        clash.groupMark = ","
        #expect(clash.groupMark == ".")
    }
}
