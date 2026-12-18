@testable import SwiftLedger
import Testing

/// The tests for the example's lines kept for other reports. Each topic of
/// the example keeps its tests in a file of its own, so that changes made side
/// by side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// The periodic rule, the P lines and the python block are kept as the
    /// file wrote them. The rule forecasts nothing here: the rent the
    /// comment block test counts is the two months the file pays.
    @Test
    func `the example keeps a periodic rule, prices and python code as written`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let kept = journal.items.compactMap { item -> String? in
            if case let .directive(line) = item { line } else { nil }
        }
        for line in [
            "~    monthly until 2025  Rent", "    Expenses:Rent          $1200.00  ; date:1/5",
            "P 2024-03-29 16:00 VTI $96.50", "P 2024-03-29 16:00:59+0100 \"BRK.B\" $401.25",
            "python", "    print(\"never run\")",
        ] {
            #expect(kept.contains(line))
        }
    }
}
