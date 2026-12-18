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

    /// The example declares a commodity alias, so the `==` clears the
    /// euros at no cost, as hledger 2.0 reads such a file.
    @Test
    func `the example's total assignment clears a priced amount at no cost`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let description = "Travel card loaded and settled in dollars"
        let card = try #require(journal.transactions.first { $0.description == description })
        #expect(card.postings.map(\.amount.quantity) == [10, 11, -10, -22, 10])
        #expect(card.postings.map { $0.price == nil } == [false, true, true, true, true])
        let ledger = Ledger(journal: journal)
        #expect(ledger.balance(for: "Assets:Travel:Card").filter { !$0.isZero }.map(\.quantity) == [11])
        #expect(ledger.balance(for: "Assets:Travel:Cash").map(\.quantity).sorted() == [-22, 10])
    }

    /// The refund is dated after the entry, so the assignment measures the
    /// card without it.
    @Test
    func `the example's assignment leaves out a posting dated after its entry`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let description = "Transit card filled beside a refund that clears later"
        let transit = try #require(journal.transactions.first { $0.description == description })
        #expect(transit.postings.map(\.amount.quantity) == [5, 30, -35])
        #expect(Ledger(journal: journal).checkBalanceAssertions().isEmpty)
    }

    /// The payment is dated before the entry, so the assignment counts it
    /// though it is written below.
    @Test
    func `the example's assignment counts an earlier-dated posting written below it`() throws {
        let journal = try JournalParser().parse(Self.exampleText)
        let description = "Parking card filled, an earlier payment written below"
        let transit = try #require(journal.transactions.first { $0.description == description })
        #expect(transit.postings.map(\.amount.quantity) == [44, -4, -40])
        #expect(Ledger(journal: journal).checkBalanceAssertions().isEmpty)
    }
}
