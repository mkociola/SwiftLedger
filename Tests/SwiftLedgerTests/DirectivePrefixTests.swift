import Foundation
@testable import SwiftLedger
import Testing

/// hledger 2.0 reads a directive with a `!` or `@` in front of its keyword as
/// the directive, and refuses the prefix in front of a `P` line and a
/// `comment` block. The lines go back as the file wrote them.
@Suite("directive prefixes") struct DirectivePrefixTests {
    @Test(arguments: ["!", "@"])
    func `a prefixed account line declares the account`(prefix: String) throws {
        let text = "\(prefix)account assets:wallet  ; type: C, alias: wallet\n\n"
            + "2024-01-02 Cash out\n    wallet  $5\n    assets:bank\n"
        let journal = try JournalParser().parse(text)
        #expect(journal.transactions.first?.postings.first?.accountName == "assets:wallet")
        #expect(Ledger(journal: journal).detailedType(of: "assets:wallet") == .cash)
        #expect(JournalSerializer().serialize(journal) == text)
    }

    @Test(arguments: ["!", "@"])
    func `a prefixed year line sets the year`(prefix: String) throws {
        let text = "\(prefix)Y 2019\n\n03-01 Rent\n    expenses:rent  $5\n    assets:bank\n"
        let journal = try JournalParser().parse(text)
        #expect(try journal.transactions.first?.date == JournalDate(year: 2019, month: 3, day: 1))
    }

    @Test(arguments: ["!P 2024-01-01 EUR $1.10\n", "@P 2024-01-01 EUR $1.10\n", "!comment\nx\nend comment\n"])
    func `a prefix hledger refuses is refused at its line`(text: String) {
        #expect {
            try JournalParser().parse(text)
        } throws: { error in
            (error as? LedgerError)?.line == 1
        }
    }
}
