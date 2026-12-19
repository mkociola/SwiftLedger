import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 holds every number below a `decimal-mark` line to the mark it
/// declares, where a `commodity` or `D` line only says how a lone mark is
/// read (issue #151). `DecimalMarkDirectiveTests` covers the directives
/// themselves.
@Suite("numbers refused under a decimal-mark line") struct DecimalMarkRefusalTests {
    /// A mark with nothing on one side of it has nothing there to group, so
    /// it divides, and below a `decimal-mark` line that declares the other
    /// mark hledger 2.0 refuses the number rather than read it by a mark the
    /// file says it does not use. The same holds for a number that divides by
    /// the other mark between two others, and for one that writes the
    /// declared mark twice. Under a `commodity` line such numbers still read
    /// (`ContradictedDeclarationTests`). The comma cases are spelled after a
    /// spaced symbol because a comma glued to one is part of the symbol.
    @Test(arguments: [
        ("decimal-mark ,", "€.500"), ("decimal-mark ,", "€5."), ("decimal-mark ,", "€1,000.5"),
        ("decimal-mark ,", "€1 000.5"), ("decimal-mark ,", "€1,000,000"), ("decimal-mark .", "EUR ,500"),
        ("decimal-mark .", "EUR 5,"), ("decimal-mark .", "$1.000,5"), ("decimal-mark .", "$1.2.34"),
    ])
    func `a number at odds with a decimal-mark line is refused`(directive: String, amount: String) throws {
        let text = "\(directive)\n\n2024-01-01 rent\n    expenses:rent    \(amount)\n    assets:bank"
        let error = try #require(throws: LedgerError.self) { try JournalParser().parse(text) }
        #expect(error.line == 4)
        guard case .unreadableAmount(amount, _) = error.withoutLocation else {
            Issue.record("expected unreadableAmount, got \(error)")
            return
        }
    }

    /// The declared mark itself still divides with nothing after it, and the
    /// other one still groups between digits.
    @Test
    func `a decimal-mark line reads the declared mark and groups the other`() throws {
        let text = """
        decimal-mark ,

        2024-01-01 rent
            expenses:rent    €5,
            expenses:rent    €1.000
            assets:bank
        """
        #expect(try DecimalMarkDirectiveTests.quantities(in: text) == [5, 1000, -1005])
    }
}
