@testable import SwiftLedger
import Testing

/// The tests for the example's account line kept as written. Each topic of the
/// example keeps its tests in a file of its own, so that changes made side by
/// side add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    /// The car's account line puts four spaces before its comment. It is the
    /// same directive as one built in code, which is written with two, and it
    /// still goes back into the file with its own four.
    @Test
    func `the example's car account line is written back as the file wrote it`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let car = try #require(journal.accountDirective(named: "Expenses:Car"))
        let built = try AccountDirective(name: "Expenses:Car", comment: "fuel, parking and the car wash")
        #expect(car == built)
        let line = "account Expenses:Car    ; fuel, parking and the car wash"
        #expect(JournalSerializer().serialize(journal).contains("\n\(line)\n"))
        #expect(JournalSerializer().serialize(Journal(items: [.accountDirective(built)]))
            == "account Expenses:Car  ; fuel, parking and the car wash")
    }
}
