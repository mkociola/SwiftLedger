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

    /// What hledger 2.0 says of a posting's account when its final part is
    /// in braces and is no lot name, `Assets:{foo}`, which it refuses as a
    /// lot error (`Ledger.checkLots()`), or `nil`. A part that reads as a lot
    /// but lacks a date or a cost is told apart from one that does not read
    /// as a lot at all.
    ///
    /// hledger reserves that part for lot subaccounts and checks the name a
    /// posting is booked under, after its `alias` and `apply account` lines.
    /// Braces anywhere else are a plain name: `Assets:{foo}:Bar`, a name of
    /// one part such as `{foo}`, and an `account` line, which hledger does
    /// not check.
    static func lotNameProblem(_ name: String) -> String? {
        guard let part = lotPart(of: name), lotSubaccount(of: name) == nil else { return nil }
        let parts = try? JournalParser.basisParts(part, in: name, isLotName: true)
        let cost = parts?.cost.flatMap { try? JournalParser().parseAmount(String($0), lineNumber: 0) }
        guard let parts, parts.date != nil || parts.label != nil || cost != nil else {
            return "invalid lot name: \(part)"
        }
        return "lot subaccount name must contain a date and cost: {\(part)}"
    }

    /// The account a lot subaccount belongs to and the lot it names, for
    /// `Assets:Broker:{2026-01-15, "first", $50}`, or `nil` for a name whose
    /// final part is no lot name.
    ///
    /// A lot name is what an amount's braces hold, read the same way
    /// (`JournalParser.basisParts(_:in:)`), held to what hledger 2.0 holds a
    /// name to: a date written `YYYY-MM-DD` and a cost, with the label
    /// optional, and neither Ledger's `=` nor a total's second pair of
    /// braces. The name is split at its last colon, so a label holding one,
    /// as the manual's own `"12:05"` does, leaves an ordinary account, as it
    /// does in hledger.
    static func lotSubaccount(of name: String) -> (parent: String, basis: CostBasis)? {
        guard let part = lotPart(of: name),
              let parts = try? JournalParser.basisParts(part, in: name, isLotName: true),
              let date = parts.date, parts.dateText?.count == 10,
              let costText = parts.cost,
              let cost = try? JournalParser().parseShapedAmount(String(costText), lineNumber: 0)
        else { return nil }
        let parent = String(name[..<name.index(part.startIndex, offsetBy: -2)])
        var basis = CostBasis(date: date, label: parts.label, cost: cost.amount)
        basis.places = cost.shape.fractionDigits
        return (parent, basis)
    }

    /// What the account's final part holds inside its braces, when it is in
    /// braces and is not the name's only part.
    ///
    /// The last byte is asked first, since finding the last character walks
    /// back over grapheme rules for every account name a posting writes. A
    /// last character equal to `}` is that one scalar, so a name whose last
    /// byte is anything else cannot pass the test after it, which still runs.
    private static func lotPart(of name: String) -> Substring? {
        guard name.utf8.last == UInt8(ascii: "}"), name.last == "}", let colon = name.lastIndex(of: ":")
        else { return nil }
        let part = name[name.index(after: colon)...]
        return part.first == "{" ? part.dropFirst().dropLast() : nil
    }
}
