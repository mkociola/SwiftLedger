import Foundation

/// The price a posting's amount was exchanged at, as written after `@` or `@@`
/// on the posting line.
///
/// A price is what lets a transaction in two commodities balance. The posting
/// `Assets:Brokerage  10 AAPL @ $150.00` moves ten shares, but what it *costs*
/// is $1,500, and it is the $1,500 that has to net against the cash leg — see
/// `Posting.balancingAmount`.
///
/// The two spellings mean the same thing and are kept apart anyway, because
/// which one the author wrote is part of the file: normalising `@@` to `@`
/// would rewrite a line the user did not ask to have rewritten.
///
/// SwiftLedger records the price on the posting that carries it and writes it
/// back. It keeps no price history — a `P` directive is preserved verbatim as
/// an unmodelled `.directive` line and is never consulted — so nothing here
/// values a holding at any date other than the one it was traded on.
/// The operator a balance assertion is written with, which decides what it
/// asserts. The raw value is the operator as hledger writes it, `=`, then an
/// optional second `=`, then an optional `*`, with nothing between them.
public enum BalanceAssertionOperator: String, Sendable, Codable, Hashable {
    /// `=`: the account's own balance in the asserted commodity, other
    /// commodities and subaccounts left out.
    case single = "="
    /// `==`: as `=`, and every other commodity the account itself has held
    /// is now zero, so the asserted one is all it holds.
    case total = "=="
    /// `=*`: as `=`, with the subaccounts' postings counted.
    case singleInclusive = "=*"
    /// `==*`: as `==`, with the subaccounts' postings counted.
    case totalInclusive = "==*"

    /// Whether every other commodity has to be zero.
    public var isTotal: Bool {
        self == .total || self == .totalInclusive
    }

    /// Whether the subaccounts' postings count.
    public var isInclusive: Bool {
        self == .singleInclusive || self == .totalInclusive
    }
}

public enum PostingPrice: Sendable, Codable, Hashable {
    /// A per-unit price, written `@`: `10 AAPL @ $150.00` costs $1,500.
    case perUnit(Amount)
    /// A price for the posting as a whole, written `@@`:
    /// `10 AAPL @@ $1,500.00` costs the same $1,500, stated outright.
    case total(Amount)

    /// The amount written after the `@` / `@@`, whichever spelling was used.
    public var amount: Amount {
        switch self {
        case let .perUnit(amount), let .total(amount): amount
        }
    }

    /// What `quantity` units cost at this price, in the price's commodity.
    ///
    /// A per-unit price multiplies. A total price is the whole cost already, so
    /// it only takes its sign from `quantity`: selling ten shares
    /// (`-10 AAPL @@ $1,500.00`) costs `-$1,500.00`, not `$1,500.00`, even
    /// though the line writes the total unsigned. A sign written on the total
    /// is kept and the quantity's applied on top of it, as hledger does, so
    /// `100 EUR @@ -110 USD` costs `-110 USD`; a zero quantity leaves the
    /// total as written.
    public func cost(of quantity: Decimal) -> Amount {
        let priced = amount
        let value: Decimal =
            switch self {
            case .perUnit: quantity * priced.quantity
            case .total: quantity < 0 ? -priced.quantity : priced.quantity
            }
        return Amount(
            quantity: value,
            commodity: priced.commodity,
            commodityIsPrefix: priced.commodityIsPrefix,
        )
    }
}

/// A single line in a journal transaction: a movement of an amount to/from
/// one account.
///
/// Positive `amount.quantity` = inflow to the account (debit in traditional terms).
/// Negative `amount.quantity` = outflow from the account (credit).
///
/// A posting is real unless the journal wrapped its account name in `(…)` or
/// `[…]`, which ledger and hledger read as virtual-posting markers — see
/// `Kind`. The delimiters are not part of the name.
public struct Posting: Sendable, Codable, Hashable {
    /// Whether this posting takes part in its transaction's balance, and how
    /// the journal writes its account name.
    ///
    /// The raw values are the JSON spelling; a posting encoded before this
    /// existed decodes as `.real`.
    public enum Kind: String, Sendable, Codable, Hashable {
        /// An ordinary posting, written bare. Real postings must sum to zero
        /// per commodity.
        case real
        /// Written `(account)`: money moved outside the double-entry books,
        /// taking no part in any balance and never checked.
        case virtual
        /// Written `[account]`: exempt from balancing against the real
        /// postings, but the bracketed postings of one transaction must sum to
        /// zero per commodity among themselves.
        case balancedVirtual
    }

    /// Full account name (e.g. `"Expenses:Food:Groceries"`), always bare: a
    /// virtual posting's `(…)` / `[…]` delimiters are stripped by the parser
    /// and written back by the serializer, so every query matches one spelling.
    public let accountName: String
    /// The name the journal wrote for the account, bare like `accountName`,
    /// when an `alias` or `apply account` line above the posting books it
    /// under another, or `nil` when it is booked under the name it was
    /// written under.
    ///
    /// Under `alias checking = Assets:Checking` a posting written `checking`
    /// is booked, queried and reported as `Assets:Checking`, as hledger reads
    /// it, and this keeps `checking`, because the alias exists so that the
    /// file can say `checking`: a rebuilt entry written with the booked name
    /// would rewrite the file's own vocabulary under the user. It is set by
    /// the parser alone, and `JournalSerializer` writes it back where it
    /// still books `accountName` (`AccountNameRewrites.spelling(of:written:)`).
    /// It takes part in `Posting ==` and is encoded, as `kind` is: two files
    /// that write one posting differently hold two different postings.
    public internal(set) var writtenAccountName: String?
    /// Whether the posting is real, virtual, or balanced virtual.
    ///
    /// `Hashable`/`Equatable` are synthesized, so this takes part in
    /// `Posting ==`. That is deliberate: a real posting is not the same posting
    /// as a bracketed one, and callers that compare postings by content — an
    /// edit re-anchoring itself after a reparse, a conflict merge weighing two
    /// versions of a file — have to see the difference.
    public let kind: Kind
    /// The signed amount. Always present in the stored model; elision is
    /// resolved during parsing before `Posting` objects are created.
    public internal(set) var amount: Amount
    /// The price `amount` was exchanged at, from a trailing `@` or `@@`, or
    /// `nil` for the ordinary single-commodity posting.
    ///
    /// A price changes what the posting contributes to its transaction's
    /// balance — see `balancingAmount`. It does not change `amount`, which
    /// stays the quantity of the commodity that actually moved.
    public internal(set) var price: PostingPrice?
    /// The lot `amount` belongs to, as the file writes it after the amount,
    /// `{2026-01-15, $50}`, or in a lot subaccount's name, or `nil` for a
    /// posting that names none. It holds only what the file wrote (`CostBasis`).
    ///
    /// A posting that adds to a lot and writes no price balances at the cost
    /// the lot names (`balancingAmount`).
    public internal(set) var costBasis: CostBasis?
    /// Whether this is a gain posting the file wrote with no amount, in an
    /// entry that disposes of a lot.
    ///
    /// hledger 2.0 gives such a posting the gain the disposal realises, which
    /// takes tracking every lot from the start of the journal to work out.
    /// The entries `Ledger` derives give it that gain; in the journal its
    /// `amount` is zero in no commodity, the amount `hledger -I` gives it,
    /// and an entry SwiftLedger rebuilds writes it with no amount, as the
    /// file did: a written `0` would claim the gain is nothing, which hledger
    /// checks and refuses.
    public internal(set) var isElidedGain = false
    /// Whether the file wrote this posting's line with no amount, in an
    /// entry holding a lot posting, which the parser filled in, or one of
    /// the postings such a line in two commodities is read as.
    ///
    /// hledger 2.0 reads such an entry by what is elided: `-10 ABC` beside an
    /// elided `assets:cash` moves the lot to cash, and beside a written
    /// `10 ABC` on a lot annotated `{}` it opens a lot with no cost, which
    /// it refuses. So the lot engine reads the posting as elided, and an
    /// entry SwiftLedger rebuilds writes it with no amount again while it is
    /// the one line of its group that does (`JournalSerializer`). Set by the
    /// parser alone; it takes part in `Posting ==` and is encoded, as
    /// `isElidedGain` is.
    var isElided = false
    /// How hledger 2.0's lot tracking read the posting, in the entries
    /// `Ledger` derives (`Ledger.transactions(from:to:)`), or `nil` for one a
    /// journal holds, which keeps what its file writes (`lotType`).
    var lotReading: LotReading?
    /// A balance assertion from a trailing `= <amount>`: what the journal
    /// claims the account's balance is *after* this posting.
    ///
    /// Parsed, carried and written back unchanged, and checked only when
    /// asked: `Ledger.checkBalanceAssertions()` replays the journal and
    /// reports every assertion that disagrees. hledger refuses such a file;
    /// an editor that did the same would leave the user no way to open it and
    /// fix the line, so no initialiser throws because an assertion is wrong
    /// and the app decides what a failure means.
    public internal(set) var balanceAssertion: Amount?
    /// Which balance `balanceAssertion` speaks of, from the operator it was
    /// written with. `.single` when the posting asserts nothing.
    public let balanceAssertionOperator: BalanceAssertionOperator
    /// Optional posting-level clearing status (overrides the transaction status).
    public let status: ClearingStatus?
    /// Inline comment text (the part after `; ` on the posting line).
    public let comment: String?
    /// Full-line comments written underneath this posting, before the next
    /// posting or the end of the transaction.
    ///
    /// Each element is the source line **verbatim**, indentation and `;`
    /// marker included, so the original layout survives a serialisation
    /// round-trip. These lines are commentary only: they are not postings and
    /// take no part in balancing.
    public let trailingComments: [String]
    /// The posting's own date, from a `date:` tag or a `[date]` bracket in its
    /// comments, or `nil` when it is dated by its transaction.
    ///
    /// A payment written on the statement date with `; date:2024-02-02` for
    /// the day it cleared counts on the day it cleared: every query `Ledger`
    /// bounds by date, and every report built on one, dates a posting by this
    /// when it is set, as hledger does. The transaction keeps its own date.
    ///
    /// The comment is the only place the date is written, so this is read
    /// from it rather than set: `Transaction.init` reads it from `comment`
    /// and `trailingComments`, since only the transaction knows the year a
    /// short date leaves out. A posting built outside a transaction has none.
    /// The rules are on `Posting.writtenDates`. It is encoded, for the one
    /// posting whose comments do not write it, a leg of an elided line split
    /// by commodity, and a decoded transaction reads the comments again.
    public internal(set) var date: JournalDate?
    /// The posting's secondary date, from a `date2:` tag or the part of a
    /// bracket after its `=`, read the way `date` is.
    ///
    /// No query reads it. hledger uses secondary dates only when asked to,
    /// and SwiftLedger does not ask, so it is carried for the app to show.
    public internal(set) var date2: JournalDate?
    /// The amount field the journal wrote, when a commodity alias converted
    /// part of it, or `nil` when the posting holds what its line wrote.
    ///
    /// Under `commodity 1.00 hrs  ; alias: 60 min` a posting written `10 min`
    /// is booked as a sixth of an hour, divided as far as a `Decimal` holds,
    /// as hledger 2.0 reads it. Written back in hours, that sixth has more
    /// digits than any file holds, and rounded it no longer pays for what the
    /// entry wrote against it, so `JournalSerializer` writes these instead and
    /// the line reads back as it did. Like `writtenAccountName`, it is set by
    /// the parser alone, takes part in `Posting ==` and is encoded. An amount
    /// whose quantity the conversion changed balances at the places its
    /// commodity's style shows, not at every digit the division left
    /// (`TransactionBalancing`), as the parser balanced it.
    public internal(set) var writtenAmounts: WrittenAmounts?

    /// The amount, price and balance assertion a posting line wrote, before a
    /// commodity alias converted them (`Posting.writtenAmounts`).
    public struct WrittenAmounts: Sendable, Codable, Hashable {
        public let amount: Amount
        public let price: PostingPrice?
        public let balanceAssertion: Amount?
    }

    /// What this posting contributes when its transaction is balanced.
    ///
    /// Without a price that is just `amount` — the common case, and the only
    /// case before prices were modelled. With one it is the cost the price
    /// states, in the price's commodity, which is how ledger balances a trade
    /// that spans two commodities: `10 AAPL @ $150.00` contributes `$1,500.00`
    /// and nets to zero against a plain `$-1,500.00` cash leg, even though no
    /// two postings share a commodity.
    ///
    /// A posting that adds to a lot and writes no price is valued at the
    /// cost its lot names, `10 AAPL {$50}` at `$500.00`, as hledger 2.0
    /// balances it, since that is what the lot cost (`basisPrice(isLiability:)`).
    /// An account whose name makes it a liability holds a short lot, which a
    /// negative amount adds to. One taking from a lot has no cost of its own
    /// and counts as its amount.
    public var balancingAmount: Amount {
        let isLiability = DetailedAccountType.inferred(from: accountName)?.base == .liability
        return (price ?? basisPrice(isLiability: isLiability))?.cost(of: amount.quantity) ?? amount
    }

    /// The account name written the way a journal writes it for this kind of
    /// posting: bare for a real one, `(name)` for a virtual one, `[name]` for a
    /// balanced virtual one.
    ///
    /// This is the spelling a register or an account picker should show, so
    /// that a reader can tell an envelope leg from an ordinary one at a
    /// glance, and the one `JournalSerializer` puts back on the line unless
    /// the journal wrote the name under an alias (`writtenAccountName`).
    public var delimitedAccountName: String {
        kind.delimited(accountName)
    }

    public init(
        accountName: String,
        kind: Kind = .real,
        amount: Amount,
        price: PostingPrice? = nil,
        balanceAssertion: Amount? = nil,
        balanceAssertionOperator: BalanceAssertionOperator = .single,
        status: ClearingStatus? = nil,
        comment: String? = nil,
        trailingComments: [String] = [],
        costBasis: CostBasis? = nil,
    ) {
        // A lot subaccount is booked under its parent, as hledger 2.0 books
        // it, and keeps the name it was given, for the file to write.
        let lot = Transaction.lotSubaccount(of: accountName)
        self.accountName = lot?.parent ?? accountName
        if lot != nil { writtenAccountName = accountName }
        self.costBasis = lot.map { costBasis?.filled(from: $0.basis) ?? $0.basis } ?? costBasis
        self.kind = kind
        self.amount = amount
        self.price = price
        self.balanceAssertion = balanceAssertion
        self.balanceAssertionOperator = balanceAssertion == nil ? .single : balanceAssertionOperator
        self.status = status
        self.comment = comment
        self.trailingComments = trailingComments
    }

    /// The keys a posting is encoded under: what its file writes and what
    /// the parser read from that. `lotReading` is no part of it, since what
    /// `Ledger` derives is never kept: a posting decoded is one a journal
    /// holds, and `Ledger` reads it again.
    private enum CodingKeys: String, CodingKey {
        case accountName, writtenAccountName, kind, amount, writtenAmounts, price, costBasis, isElidedGain, isElided
        case balanceAssertion, balanceAssertionOperator, status, comment, trailingComments, date, date2
    }

    /// Decodes a posting, treating a missing `kind`, `trailingComments`,
    /// `price`, `balanceAssertion`, `balanceAssertionOperator`, `date`,
    /// `date2`, `writtenAccountName`, `writtenAmounts`, `costBasis`,
    /// `isElidedGain` or `isElided` key as absent so that JSON written
    /// before those keys existed still decodes. A
    /// posting with no `kind` is real, which is what every posting written
    /// before virtual ones were modelled was, and one with no operator
    /// asserts a single commodity, which is how every assertion was read then.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .accountName)
        writtenAccountName = try container.decodeIfPresent(String.self, forKey: .writtenAccountName)
        // JSON written before lot subaccounts were booked under their parent
        // holds the whole name, which is read as `init` reads it.
        let lot = writtenAccountName == nil ? Transaction.lotSubaccount(of: name) : nil
        accountName = lot?.parent ?? name
        if lot != nil { writtenAccountName = name }
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .real
        amount = try container.decode(Amount.self, forKey: .amount)
        price = try container.decodeIfPresent(PostingPrice.self, forKey: .price)
        costBasis = try container.decodeIfPresent(CostBasis.self, forKey: .costBasis) ?? lot?.basis
        isElidedGain = try container.decodeIfPresent(Bool.self, forKey: .isElidedGain) ?? false
        isElided = try container.decodeIfPresent(Bool.self, forKey: .isElided) ?? false
        balanceAssertion = try container.decodeIfPresent(Amount.self, forKey: .balanceAssertion)
        let written = try container.decodeIfPresent(BalanceAssertionOperator.self, forKey: .balanceAssertionOperator)
        balanceAssertionOperator = balanceAssertion == nil ? .single : written ?? .single
        status = try container.decodeIfPresent(ClearingStatus.self, forKey: .status)
        comment = try container.decodeIfPresent(String.self, forKey: .comment)
        trailingComments = try container.decodeIfPresent([String].self, forKey: .trailingComments) ?? []
        date = try container.decodeIfPresent(JournalDate.self, forKey: .date)
        date2 = try container.decodeIfPresent(JournalDate.self, forKey: .date2)
        writtenAmounts = try container.decodeIfPresent(WrittenAmounts.self, forKey: .writtenAmounts)
    }
}

// MARK: - Delimiters

public extension Posting.Kind {
    /// `name` written the way a journal writes it for this kind.
    func delimited(_ name: String) -> String {
        switch self {
        case .real: name
        case .virtual: "(\(name))"
        case .balancedVirtual: "[\(name)]"
        }
    }
}

extension Posting.Kind {
    /// The bare name and the kind a written account token states: `(name)` is
    /// virtual, `[name]` balanced virtual, anything else real and taken
    /// verbatim.
    ///
    /// Both ends must match and there must be something between them, so an
    /// unmatched bracket (`[Reserve:capital`) is part of the name, as are
    /// parentheses in the middle of one (`Assets:Car (old)`) and an empty pair
    /// (`()`), which `Transaction` refuses as a name with an empty part.
    /// Only the outermost pair is stripped: `((A))` is the virtual account
    /// named `(A)`. Space just inside the delimiters is part of the
    /// name, as hledger 2.0 reads it, so `( Reserve:capital )` is another
    /// account than `(Reserve:capital)`, and is written back with its spaces.
    ///
    /// The parser reads every posting line through this, on the token past the
    /// status marker and the two-space gap. `Transaction` refuses a real
    /// posting whose name this does not answer `.real` for, because such a
    /// name is written bare and would come back from the next parse virtual.
    static func split(_ token: String) -> (name: String, kind: Posting.Kind) {
        guard token.count >= 3,
              let open = token.first, let close = token.last,
              let kind = Posting.Kind(open: open, close: close) else { return (token, .real) }
        let inner = String(token.dropFirst().dropLast())
        guard !inner.isEmpty else { return (token, .real) }
        return (inner, kind)
    }

    /// The kind a pair of delimiters states, or `nil` when they are not a
    /// matched virtual-posting pair.
    init?(open: Character, close: Character) {
        switch (open, close) {
        case ("(", ")"): self = .virtual
        case ("[", "]"): self = .balancedVirtual
        default: return nil
        }
    }
}
