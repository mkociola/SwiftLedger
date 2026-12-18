import Foundation
@testable import SwiftLedger
import Testing

/// A journal, a rules file and CSV data are files anyone may have written,
/// so no line of one may stop the process or keep it busy for good. Each
/// input here did one or the other: it ran the stack out through a function
/// calling itself for every character, passed the largest `Int`, or was
/// read again from every character of itself.
@Suite("input written to break the reader") struct UntrustedInputTests {
    static func repeated(_ text: String, _ count: Int) -> String {
        String(repeating: text, count: count)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a field that fails its format is refused without trying every split of its digits`() {
        let format = Self.repeated("%Y", 10) + "!"
        #expect(throws: LedgerError.self) {
            try CSVDate.read(Self.repeated("1", 60), format: format, timeZone: nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `a format of a hundred thousand characters is read`() throws {
        let dashes = Self.repeated("-", 100_000)
        let date = try CSVDate.read("2024" + dashes, format: "%Y" + dashes, timeZone: nil)
        #expect(try date == JournalDate(year: 2024, month: 1, day: 1))
        #expect(throws: LedgerError.self) {
            try CSVDate.read(Self.repeated("1", 1000), format: Self.repeated("%-d", 1000), timeZone: nil)
        }
    }
}
