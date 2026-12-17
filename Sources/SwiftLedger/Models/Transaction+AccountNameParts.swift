// MARK: - Account names hledger 2.0 refuses

import Foundation

extension Transaction {
    /// What `LedgerError.invalidAccountName` says about a name with an empty
    /// part, in hledger's words.
    static let emptyPartRule = "it has an empty part: an account name can't begin or end with ':', or contain '::'"

    /// Whether `name` has an empty part, `a::b`, `:a`, `a:` or nothing at
    /// all, which hledger 2.0 refuses wherever a line writes one. It looks
    /// inside a virtual posting's delimiters, so `()` and `(([]))` are
    /// refused too, as hledger refuses them.
    static func hasEmptyPart(_ name: some StringProtocol) -> Bool {
        let name = unwrapped(String(name))
        return name.isEmpty || name.first == ":" || name.last == ":"
            || hasAdjacentBytes(name) { $0 == 0x3A } && name.contains("::")
    }

    /// Whether `unwrapped(_:)` takes a pair off `name`. The ends are asked
    /// before the length, which counts every character: nearly no name is
    /// wrapped, and this runs on every posting a file parses.
    static func isWrapped(_ name: String) -> Bool {
        guard let open = name.first, let close = name.last else { return false }
        return Posting.Kind(open: open, close: close) != nil && name.count > 1
    }

    /// `name` with every pair of parentheses or brackets around it taken
    /// off, `((a))` and `[(a)]` both `a`, which is the name hledger 2.0 books
    /// such a line under. A pair that does not match, `(a]`, stays.
    static func unwrapped(_ name: String) -> String {
        guard isWrapped(name) else { return name }
        var name = name[...]
        while name.count > 1, let open = name.first, let close = name.last {
            guard Posting.Kind(open: open, close: close) != nil else { break }
            name = name.dropFirst().dropLast()
        }
        return String(name)
    }

    /// Refuses a posting's name hledger 2.0 refuses to read, one with an
    /// empty part, so that a transaction built in code is never written on a
    /// line the next parse refuses. The parser has refused such a line at
    /// the posting already, where it can say which line it was.
    static func validateAccountNameParts(_ postings: [Posting]) throws {
        for posting in postings {
            try requireWholeParts(posting.writtenAccountName ?? posting.accountName)
        }
    }

    /// Refuses a name with an empty part.
    ///
    /// hledger checks the name a line writes and not what an `alias` makes
    /// of it, so `Assets::Bank` reached through `alias bank = Assets::Bank`
    /// loads there and here: the caller hands in the written name.
    static func requireWholeParts(_ name: String) throws {
        guard !hasEmptyPart(name) else { throw LedgerError.invalidAccountName(name, reason: emptyPartRule) }
    }

    /// Whether a posting's account has a final part in braces that is not
    /// a lot name, `Assets:{foo}`, which hledger 2.0 refuses as a lot error
    /// (`Ledger.checkLotNames()`).
    ///
    /// hledger reserves that part for lot subaccounts and checks the name a
    /// posting is booked under, after its `alias` and `apply account` lines.
    /// Braces anywhere else are a plain name: `Assets:{foo}:Bar`, a name of
    /// one part such as `{foo}`, and an `account` line, which hledger does
    /// not check.
    static func hasInvalidLotPart(_ name: String) -> Bool {
        guard let part = lotPart(of: name) else { return false }
        return !isLotName(part)
    }

    /// The price per unit the lot subaccount an account names states, `@
    /// $50` for `Assets:Broker:{2026-01-15, $50}`, when `amount` adds to the
    /// lot, or `nil` for an account that names none.
    static func lotPrice(of name: String, for amount: Amount) -> PostingPrice? {
        guard amount.quantity > 0 else { return nil }
        return lotPart(of: name).flatMap(lotCost).map(PostingPrice.perUnit)
    }

    /// What the account's final part holds inside its braces, when it is in
    /// braces and is not the name's only part.
    private static func lotPart(of name: String) -> Substring? {
        guard name.last == "}", let colon = name.lastIndex(of: ":") else { return nil }
        let part = name[name.index(after: colon)...]
        return part.first == "{" ? part.dropFirst().dropLast() : nil
    }

    /// Whether `text`, what a final `{…}` part holds, is a complete lot name
    /// as hledger 2.0 reads one, `DATE, "LABEL", COST`: the date written
    /// `YYYY-MM-DD`, the label optional, and the cost one amount, as in
    /// `2026-01-15, $50`. hledger also takes a comma after the cost, and
    /// needs none after the label.
    static func isLotName(_ text: Substring) -> Bool {
        lotCost(text) != nil
    }

    /// The cost a lot name states, `nil` when `text` is not one.
    private static func lotCost(_ text: Substring) -> Amount? {
        let parts = text.split(separator: ",", maxSplits: 1)
        guard parts.count == 2, isLotDate(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        var cost = parts[1].drop { $0 == " " || $0 == "\t" }
        if cost.first == "\"" {
            guard let close = cost.dropFirst().firstIndex(of: "\"") else { return nil }
            cost = cost[cost.index(after: close)...].drop { $0 == " " || $0 == "\t" }
            if cost.first == "," { cost = cost.dropFirst() }
        }
        if cost.last == "," { cost = cost.dropLast() }
        return try? JournalParser().parseAmount(String(cost), lineNumber: 0)
    }

    /// Whether `text` is a date of the one shape a lot name takes it in.
    private static func isLotDate(_ text: String) -> Bool {
        let fields = text.split(separator: "-", omittingEmptySubsequences: false)
        let isDigits = { (field: Substring) in field.allSatisfy { $0.isASCII && $0.isNumber } }
        guard fields.map(\.count) == [4, 2, 2], fields.allSatisfy(isDigits) else { return false }
        let numbers = fields.compactMap { Int($0) }
        return (try? JournalDate(year: numbers[0], month: numbers[1], day: numbers[2])) != nil
    }
}
