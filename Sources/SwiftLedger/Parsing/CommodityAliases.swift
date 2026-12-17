// MARK: - Other names a `commodity` line declares for its commodity

import Foundation

/// The commodity aliases a journal's file tree declares, and what they make
/// of an amount written with one.
///
/// An `alias:` tag on a `commodity` line, or on a comment line straight under
/// it, names another symbol for the commodity, and hledger 2.0 converts every
/// amount written with it to the commodity the line declares, so that `$5`
/// under `commodity USD 1.00  ; alias: $` is 5 USD and combines with the
/// other dollars. An alias with a quantity, `alias: 60 min` under `commodity
/// 1.00 hrs`, is a smaller unit: 30 min is 0.5 hrs. A declaration counts
/// throughout its file tree, above it as well as below, so `JournalParser`
/// reads the tree once to find the declarations and again with them when
/// there are any (`parse(_:)`).
struct CommodityAliases {
    struct Alias {
        /// The commodity the `commodity` line declares.
        var commodity: String
        /// The side its sample amount writes it on, `nil` for a line with no
        /// sample, which leaves an amount on the side it was written.
        var isPrefix: Bool?
        /// How many of the alias make one of the commodity.
        var quantity: Decimal
    }

    private var aliases: [String: Alias] = [:]
    /// The decimal places each commodity's style shows, which an amount
    /// converted into it from a smaller unit is balanced at (`learnPlaces`).
    private var places: [String: Int] = [:]

    var isEmpty: Bool {
        aliases.isEmpty
    }

    init() {}

    /// The aliases every `commodity` line of `journal`'s file tree declares.
    ///
    /// - Throws: `LedgerError.unreadableDirective`, as hledger 2.0 refuses
    ///   them, for an alias with no symbol or a quantity of zero, one
    ///   declared on two commodities, and a commodity that has aliases and
    ///   is an alias itself.
    init(journal: Journal) throws {
        var lines: [String: String] = [:]
        try read(journal, lines: &lines)
        for (alias, line) in lines {
            let name = aliases[alias]?.commodity ?? alias
            if let other = aliases[name], other.commodity != name {
                throw LedgerError.unreadableDirective(
                    line, reason: "commodity '\(name)' has aliases, but is also an alias of another commodity",
                )
            }
        }
    }

    private mutating func read(_ journal: Journal, lines: inout [String: String]) throws {
        for (offset, item) in journal.items.enumerated() {
            if case let .include(included) = item {
                for child in included.journals {
                    try read(child, lines: &lines)
                }
            }
            guard case let .directive(line) = item, line.hasPrefix("commodity ") else { continue }
            let below = journal.items[(offset + 1)...].prefix {
                if case let .comment(text) = $0 { text.isIndentedLine } else { false }
            }
            let tagLines = [line] + below.compactMap { if case let .comment(text) = $0 { text } else { nil } }
            try declare(from: line, tags: tagLines, lines: &lines)
        }
    }

    private mutating func declare(from line: String, tags tagLines: [String], lines: inout [String: String]) throws {
        let parser = JournalParser()
        let (main, comment) = parser.splitInlineComment(line)
        let values = ([comment ?? ""] + tagLines.dropFirst()).flatMap(Tag.all(in:))
            .filter { $0.name == "alias" }.map(\.value)
        guard !values.isEmpty else { return }
        let sample = main.dropFirst("commodity ".count).trimmingCharacters(in: .whitespaces)
        let declared = try? parser.parseShapedAmount(sample, lineNumber: 0).amount
        let commodity = declared?.commodity ?? Self.unquoted(sample)
        for value in values {
            let written = (try? parser.parseShapedAmount(value, lineNumber: 0).amount).flatMap {
                $0.commodity.isEmpty ? nil : $0
            }
            let symbol = written?.commodity ?? Self.unquoted(value)
            let quantity = written?.quantity ?? 1
            guard !symbol.isEmpty, quantity != 0 else {
                throw LedgerError.unreadableDirective(line, reason: "an alias: tag names another symbol for it")
            }
            if let known = aliases[symbol], known.commodity != commodity {
                throw LedgerError.unreadableDirective(
                    line, reason: "alias '\(symbol)' is declared on more than one commodity",
                )
            }
            aliases[symbol] = Alias(
                commodity: commodity, isPrefix: declared.map(\.commodityIsPrefix), quantity: quantity,
            )
            lines[symbol] = line
        }
    }

    private static func unquoted(_ text: String) -> String {
        guard text.count >= 2, text.first == "\"", text.last == "\"" else { return text }
        return String(text.dropFirst().dropLast())
    }

    /// Learns the places each commodity's style shows, as hledger 2.0
    /// settles a style: the places its `commodity` line's sample writes,
    /// from `declared`, the formats of a reading that took in the directives
    /// alone, or else the most places an amount written in it shows, from
    /// `observed`, a reading that left every alias unconverted.
    mutating func learnPlaces(declared: [String: CommodityFormat], observed: [String: CommodityFormat]) {
        for alias in aliases.values {
            places[alias.commodity] = declared[alias.commodity]?.fractionDigits
                ?? observed[alias.commodity]?.maxFractionDigits ?? 0
        }
    }

    /// `amount` in the commodity its symbol is an alias of, or as it is. A
    /// smaller unit divides to ten decimal places, half to even, as hledger
    /// 2.0 divides it: 10 min is 0.1666666667 hrs.
    func converted(_ amount: Amount) -> Amount {
        guard let alias = aliases[amount.commodity] else { return amount }
        var quantity = amount.quantity / alias.quantity
        var exact = quantity
        NSDecimalRound(&quantity, &exact, 10, .bankers)
        return Amount(
            quantity: quantity, commodity: alias.commodity,
            commodityIsPrefix: alias.isPrefix ?? amount.commodityIsPrefix,
        )
    }

    /// `posting` with every amount it writes converted. A unit price on an
    /// amount in a smaller unit is multiplied by the unit's quantity, and
    /// becomes the total price when the amount does not divide exactly, as
    /// hledger 2.0 keeps the cost exact: `10 min @ $1` is `0.1666… hrs @@
    /// $10`. An amount whose quantity changed balances at the places its
    /// commodity's style shows, as hledger 2.0 balances it, since the digits
    /// the line wrote were the alias's: `10 min` pays for `-0.17 hrs` under
    /// `commodity 1.00 hrs`.
    func converted(_ posting: JournalParser.RawPosting) -> JournalParser.RawPosting {
        guard !aliases.isEmpty else { return posting }
        var result = posting
        result.balanceAssertion = posting.balanceAssertion.map(converted)
        result.assertionCost = posting.assertionCost.map(converted)
        result.price = posting.price.map(converted)
        guard let amount = posting.amount else { return result }
        let canonical = converted(amount)
        result.amount = canonical
        let quantity = aliases[amount.commodity]?.quantity ?? 1
        guard quantity != 1 else { return result }
        result.written.amount = places[canonical.commodity] ?? 0
        if case let .perUnit(price) = result.price {
            let exact = canonical.quantity * quantity == amount.quantity
            let factor = exact ? quantity : abs(amount.quantity)
            let cost = Amount(
                quantity: price.quantity * factor, commodity: price.commodity,
                commodityIsPrefix: price.commodityIsPrefix,
            )
            result.price = exact ? .perUnit(cost) : .total(cost)
            result.written.price = nil
        }
        return result
    }

    private func converted(_ price: PostingPrice) -> PostingPrice {
        switch price {
        case let .perUnit(amount): .perUnit(converted(amount))
        case let .total(amount): .total(converted(amount))
        }
    }
}
