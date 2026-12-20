@testable import SwiftLedger
import Testing

/// The tests for the example's comment blocks and other comment lines. Each
/// topic of the example keeps its tests in a file of its own, so that changes
/// made side by side add to different files rather than all growing one past
/// the length SwiftLint allows.
extension ExampleJournalTests {
    /// The comment block in the example parks a rent entry that must not be
    /// booked. If it were, rent would be three months rather than two and the
    /// block's lines would not come back as the directives the round-trip
    /// relies on.
    @Test
    func `the example's comment block is text, not data`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        #expect(!journal.transactions.contains { $0.description == "Rent for March" })
        #expect(journal.directives == [
            "    decimal-mark ,",
            "    format $1.000,00",
            "assert none daily  Assets:Savings balance:<+$1000.00",
            "assert some every 15th day to 2024-03-15  Income:Salary",
            "apply year 2024",
            "end apply year",
            "!apply year 2024",
            "end apply year",
            "commodity €1.000,00",
            // The line of four spaces under the car wash is kept as it came.
            "    ",
            "comment",
            "Draft of the March rent, not yet due. Everything in here is text.",
            "2024-03-01 * Rent for March",
            "    Expenses:Rent          $1200.00",
            "    Assets:Checking",
            "end comment",
            "commodity \"BRK.B\"",
            "commodity VXUS  ; lots:",
            "commodity 1.00 CAD  ; alias: C$",
            "commodity 1.00 hrs  ; alias: 60 min",
            "D $1000.00",
            "commodity 1000,",
            "include sample-include.ledger",
            "include sample-card.csv",
            "alias checking = Assets:Checking",
            "end aliases",
            "apply account Expenses",
            "end apply account",
            "apply account Expenses:",
            "alias cab = Transport",
            "end aliases",
            "end apply account",
            "end aliases",
            "~    monthly until 2025  Rent",
            "    Expenses:Rent          $1200.00  ; date:1/5",
            "    Assets:Checking",
            "P 2024-03-29 16:00 VTI $96.50",
            "P 2024-03-29 16:00:59+0100 \"BRK.B\" $401.25",
            "python",
            "    print(\"never run\")",
            "decimal-mark .",
            "decimal-mark ,",
        ])
        let rent = Ledger(journal: journal).balance(for: "Expenses:Rent")
        #expect(rent.map(\.quantity) == [2400])
    }

    /// The example writes comment lines with every marker hledger 2.0 reads,
    /// and with none it refuses, so `hledger check` passes on it too.
    @Test
    func `the example's comment lines use the markers hledger 2.0 reads`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let markers = Set(journal.items.compactMap { item -> Character? in
            guard case let .comment(text) = item else { return nil }
            return text.first { $0 != " " && $0 != "\t" }
        })
        #expect(markers == [";", "#", "*"])
    }

    /// The parking entry writes its comment after one space, and a `;` in its
    /// code. The description stops at the first `;` past the code, as hledger
    /// reads it, so the note is the entry's comment and not part of the payee.
    @Test
    func `the example reads a comment after one space on the entry line`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let parking = try #require(journal.transactions.first { $0.code == "P;7" })
        #expect(parking.description == "Parking")
        #expect(parking.comment == "paid at the machine")
    }
}
