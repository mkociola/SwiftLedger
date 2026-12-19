@testable import SwiftLedger
import Testing

/// SwiftLedger reads no price from a `P` line, but refuses one hledger 2.0
/// refuses, as `hledger print` judged each line here.
@Suite("P lines") struct PriceDirectiveTests {
    @Test(arguments: [
        "P 2024-01-01 12:00:00 X 5",
        "P 2024-01-01 \"X Y\" 5",
        "P 2024-01-01 X 5 Y extra",
        "P 2024-01-01 X $5",
        "P 2024-01-01 X 1E3",
        "P2024-01-01 X 5",
        "P 01-01 X 5",
        "P 2024-01-01 X (5)",
        "P 2024-01-01 X 5  ; c",
        "P 2024-01-01 € 5",
        "P 2024-01-01 X -5",
    ])
    func `a P line hledger reads loads`(line: String) throws {
        #expect(try JournalParser().parse(line + "\n").directives == [line])
    }

    @Test(arguments: [
        "P 2024-01-01 X abc",
        "P bad X 5",
        "P 2024-01-01 5 X",
        "P 2024-01-01 X",
        "P 2024-01-01 X $",
        "P 2024-01-01 X ; 5",
        "P 2024-01-01",
    ])
    func `a P line hledger refuses refuses the file at its line`(line: String) {
        #expect { try JournalParser().parse("; first\n" + line + "\n") } throws: { ($0 as? LedgerError)?.line == 2 }
    }
}
