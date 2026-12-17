@testable import SwiftLedger
import Testing

/// The tests for the example's balance assignment. Each topic of the example
/// keeps its tests in a file of its own, so that changes made side by side
/// add to different files rather than all growing one past the length
/// SwiftLint allows.
extension ExampleJournalTests {
    @Test
    func `the example shows a balance assignment`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let topUp = try #require(journal.transactions.first { $0.description == "Top up the petty cash tin" })

        #expect(topUp.postings.map(\.accountName) == ["Assets:PettyCash", "Assets:Checking"])
        #expect(topUp.postings.map(\.amount.quantity) == [50, -50])
        let asserted = Amount(quantity: 50, commodity: "$", commodityIsPrefix: true)
        #expect(topUp.postings.first?.balanceAssertion == asserted)
        #expect(topUp.postings.first?.balanceAssertionOperator == .single)
        #expect(Ledger(journal: journal).checkBalanceAssertions().isEmpty)
    }

    /// `=*` measures the wallet with its coin pocket and moves dollars
    /// alone, as hledger 2.0 reads it: the pound coin stays put.
    @Test
    func `the example's inclusive assignment moves only the commodity it names`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let fill = try #require(journal.transactions.first { $0.description == "Fill the wallet" })
        #expect(fill.postings.map(\.accountName) == ["Assets:Wallet", "Assets:Checking"])
        #expect(fill.postings.map(\.amount.quantity) == [40, -40])
        #expect(fill.postings.first?.balanceAssertionOperator == .singleInclusive)
        let ledger = Ledger(journal: journal)
        #expect(ledger.balance(for: "Assets:Wallet:Coins").map(\.quantity) == [1])
        #expect(ledger.checkBalanceAssertions().isEmpty)
    }

    @Test
    func `the example's assignment with a cost pays at the rate written`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let pounds = try #require(journal.transactions.first { $0.description == "Pounds for the trip" })
        #expect(pounds.postings.map(\.amount.quantity) == [20, -25])
        let rate = Amount(quantity: 1.25, commodity: "$", commodityIsPrefix: true)
        #expect(pounds.postings.first?.price == .perUnit(rate))
        #expect(pounds.postings.first?.balanceAssertion?.quantity == 20)
    }
}
