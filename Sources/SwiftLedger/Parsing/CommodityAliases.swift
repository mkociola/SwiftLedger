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
    /// Whether an error is located at its line, which takes writing the
    /// file out (`init(journal:locatingErrors:)`).
    private var locatesErrors = true

    var isEmpty: Bool {
        aliases.isEmpty
    }

    init() {}

    /// The aliases every `commodity` line of `journal`'s file tree declares.
    ///
    /// - Throws: `LedgerError.unreadableDirective`, as hledger 2.0 refuses
    ///   them, for an alias with no symbol or a quantity that is not
    ///   positive, one
    ///   declared on two commodities, and a commodity that has aliases and
    ///   is an alias itself, located at the line as the parser locates an
    ///   error (`LedgerError.inJournal`, and `LedgerError.inIncludedFile` in
    ///   an included file). hledger names the first line declaring an alias
    ///   two commodities share, and the line declaring an alias for a
    ///   commodity that is an alias itself. With `locatingErrors` false the
    ///   error is not located, which is how `JournalSerializer` asks, since
    ///   locating it writes the file out again.
    init(journal: Journal, locatingErrors: Bool = true) throws {
        locatesErrors = locatingErrors
        var lines: [String: Declaration] = [:]
        try read(journal, locate: { $0 }, lines: &lines)
        for (alias, declaration) in lines {
            let name = aliases[alias]?.commodity ?? alias
            if let other = aliases[name], other.commodity != name {
                let reason = "commodity '\(name)' has aliases, but is also an alias of another commodity"
                throw declaration.locate(.unreadableDirective(declaration.line, reason: reason))
            }
        }
    }

    /// An error already located at a line other than the one being read.
    private struct Located: Error {
        var error: LedgerError
    }

    /// The line an alias was first declared on, and how to locate an error
    /// at it.
    private struct Declaration {
        var line: String
        var locate: (LedgerError) -> LedgerError
    }

    private mutating func read(
        _ journal: Journal, locate: @escaping (LedgerError) -> LedgerError, lines: inout [String: Declaration],
    ) throws {
        let parser = JournalParser()
        let locates = locatesErrors
        var inBlockComment = false
        /// The line of an item is counted only for an error, as the
        /// serializer writes the file, which an unedited file it replays.
        /// It is made only for an item that may locate one, an include or a
        /// `commodity` line, and not for each of the entries around them.
        func locating(_ offset: Int) -> (LedgerError) -> LedgerError {
            { error in
                guard locates else { return error }
                let line = JournalSerializer().serializedFiles(journal)[0].itemLines[offset]
                return locate(.inJournal(line: line, entry: nil, underlying: error))
            }
        }
        // Each item is read in place, so that no entry is copied out.
        for offset in journal.items.indices {
            let written: String
            switch journal.items[offset] {
            // A `commodity` line between `comment` and `end comment` is text,
            // and hledger converts nothing for an alias it names.
            case let .directive(line) where inBlockComment || parser.isCommentBlockStart(line):
                inBlockComment = !inBlockComment || !parser.isCommentBlockEnd(line)
                continue
            case let .include(included):
                let here = locating(offset)
                for child in included.journals {
                    let path = child.file?.path ?? ""
                    try read(child, locate: { here(.inIncludedFile(path, underlying: $0)) }, lines: &lines)
                }
                continue
            case let .directive(line):
                written = line
            default:
                continue
            }
            // The keyword ends at a space or a tab, as `declareFormat` reads
            // it. hledger converts `$5` under `commodity<tab>USD 1.00 ; alias:
            // $` as it does under the line written with a space.
            let line = JournalParser.directive(written)
            guard line.hasPrefix("commodity"), line.dropFirst("commodity".count).first?.isWhitespace == true
            else { continue }
            let here = locating(offset)
            do {
                try declare(from: line, tags: Self.tags(declaredAt: offset, in: journal), lines: &lines, locate: here)
            } catch let located as Located {
                throw located.error
            } catch let error as LedgerError {
                throw here(error)
            }
        }
    }

    /// Every `commodity` line of `journal`'s file tree in the order hledger
    /// reads them, with the tags its comment and the indented comment lines
    /// straight under it write.
    ///
    /// The keyword ends at a space or a tab, and a line inside a block
    /// comment is text, as `read(_:locate:lines:)` reads them.
    static func commodityLines(of journal: Journal) -> [(line: String, tags: [Tag])] {
        let parser = JournalParser()
        var inBlockComment = false
        return journal.items.indices.flatMap { offset -> [(line: String, tags: [Tag])] in
            let item = journal.items[offset]
            if case let .directive(line) = item, inBlockComment || parser.isCommentBlockStart(line) {
                inBlockComment = !inBlockComment || !parser.isCommentBlockEnd(line)
                return []
            }
            switch item {
            case let .include(included):
                return included.journals.flatMap(commodityLines)
            case let .directive(written):
                let line = JournalParser.directive(written)
                guard line.hasPrefix("commodity"), line.dropFirst("commodity".count).first?.isWhitespace == true
                else { return [] }
                return [(line, tags(declaredAt: offset, in: journal))]
            default:
                return []
            }
        }
    }

    /// The tags the `commodity` line at `offset` in `journal` writes in its
    /// comment and the indented comment lines straight under it.
    static func tags(declaredAt offset: Int, in journal: Journal) -> [Tag] {
        guard case let .directive(line) = journal.items[offset] else { return [] }
        let below = journal.items[(offset + 1)...].prefix {
            if case let .comment(text) = $0 { text.isIndentedTagLine } else { false }
        }
        let comment = split(JournalParser.directive(line)).comment ?? ""
        let lines = below.compactMap { if case let .comment(text) = $0 { String(text.commentText) } else { nil } }
        let tagLines = [comment] + lines
        return tagLines.flatMap(Tag.all(in:))
    }

    /// The commodity a `commodity` line declares, and its sample amount
    /// when it writes one.
    static func commodity(declaredBy line: String) -> (name: String, sample: Amount?) {
        let sample = JournalParser.sampleAmount(split(line).sample)
        let declared = try? JournalParser().parseShapedAmount(sample, lineNumber: 0).amount
        return (declared?.commodity ?? unquoted(sample), declared)
    }

    /// The sample and the comment of a `commodity` line, split at its first
    /// `;`, which needs no space in front of it there, as hledger reads the
    /// line: `commodity USD ; alias: $` declares an alias.
    private static func split(_ line: String) -> (sample: String, comment: String?) {
        let (sample, comment) = JournalParser().splitPostingComment(String(line.dropFirst("commodity ".count)))
        return (sample ?? "", comment)
    }

    private mutating func declare(
        from line: String, tags: [Tag], lines: inout [String: Declaration],
        locate: @escaping (LedgerError) -> LedgerError,
    ) throws {
        let parser = JournalParser()
        let values = tags.filter { $0.name.lowercased() == "alias" }.map(\.value)
        guard !values.isEmpty else { return }
        let (commodity, declared) = Self.commodity(declaredBy: line)
        for value in values {
            let written = (try? parser.parseShapedAmount(value, lineNumber: 0).amount).flatMap {
                $0.commodity.isEmpty ? nil : $0
            }
            let symbol = written?.commodity ?? Self.unquoted(value)
            let quantity = written?.quantity ?? 1
            // Anything but an amount or a symbol alone is refused, as hledger
            // 2.0 refuses it, `min x` or `a.b` say, and so is a `;`, which
            // hledger reads into the value and no symbol takes.
            let isQuoted = value.count > 2 && value.first == "\"" && symbol.allSatisfy { $0 != "\"" }
            let isSymbol = written != nil || isQuoted || JournalParser.isBareSymbol(value)
            guard isSymbol, !value.contains(";"), !symbol.isEmpty, quantity > 0 else {
                throw LedgerError.unreadableDirective(line, reason: "an alias: tag names another symbol for it")
            }
            // A commodity named as its own alias converts nothing, and
            // hledger lets another commodity take the name as an alias.
            guard symbol != commodity else { continue }
            if let known = aliases[symbol], known.commodity != commodity, let first = lines[symbol] {
                throw Located(error: first.locate(.unreadableDirective(
                    first.line, reason: "alias '\(symbol)' is declared on more than one commodity",
                )))
            }
            aliases[symbol] = Alias(
                commodity: commodity, isPrefix: declared.map(\.commodityIsPrefix), quantity: quantity,
            )
            lines[symbol] = lines[symbol] ?? Declaration(line: line, locate: locate)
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
    /// smaller unit divides to as many places as a `Decimal` holds, as
    /// hledger 2.0 divides it to far more than it shows: 10 min is
    /// 0.1666… hrs, and three times 20 min make 1 hrs, not 0.9999999999.
    func converted(_ amount: Amount) -> Amount {
        guard let alias = aliases[amount.commodity] else { return amount }
        let quantity = amount.quantity / alias.quantity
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
    /// `commodity 1.00 hrs`. A lot's cost written after the amount is per
    /// unit of the alias, and is scaled the same way; one a lot subaccount's
    /// name writes is per unit of the commodity already, as hledger reads it,
    /// and is kept.
    func converted(_ posting: JournalParser.RawPosting) -> JournalParser.RawPosting {
        // With no alias every amount reads as written, so what the line
        // wrote and what it reads as are the same and nothing is kept.
        guard !aliases.isEmpty else { return posting }
        var result = convertedAmounts(posting)
        // What the line wrote is kept for the serializer to write back
        // (`Posting.writtenAmounts`). A line with no amount is a balance
        // assignment, whose amounts the parser makes.
        guard let amount = posting.amount else { return result }
        let written = Posting.WrittenAmounts(
            amount: amount, price: posting.price, balanceAssertion: posting.balanceAssertion,
        )
        let now = Posting.WrittenAmounts(
            amount: result.amount ?? amount, price: result.price, balanceAssertion: result.balanceAssertion,
        )
        if now != written { result.writtenAmounts = written }
        return result
    }

    /// Whether a line writing `written` reads as `posting`'s amounts with
    /// these aliases, so that the serializer may write it back: not once the
    /// alias that converted it is gone, or the posting's amount has changed.
    func reads(_ written: Posting.WrittenAmounts, as posting: Posting) -> Bool {
        let read = convertedAmounts(JournalParser.RawPosting(
            accountName: "", kind: .real, amount: written.amount, price: written.price,
            balanceAssertion: written.balanceAssertion, lineNumber: 0,
        ))
        return read.amount == posting.amount && read.price == posting.price
            && read.balanceAssertion == posting.balanceAssertion
    }

    private func convertedAmounts(_ posting: JournalParser.RawPosting) -> JournalParser.RawPosting {
        guard !aliases.isEmpty else { return posting }
        var result = posting
        result.balanceAssertion = posting.balanceAssertion.map(converted)
        result.assertionCost = posting.assertionCost.map(converted)
        result.price = posting.price.map(converted)
        // A price in an alias of several units counts at the digits its
        // converted quantity needs, not at those the line wrote, as hledger
        // 2.0 counts it: alone in its entry, `@ 30 min` is half an hour
        // that no rounding to whole minutes takes away.
        if let price = posting.price?.amount, (aliases[price.commodity]?.quantity ?? 1) != 1 {
            result.written.price = nil
        }
        let units = posting.amount.flatMap { aliases[$0.commodity]?.quantity } ?? 1
        result.costBasis = posting.costBasis.map { basis in
            guard basis.written != nil else { return basis }
            let cost = basis.cost.map { converted($0) * units }
            var scaled = CostBasis(date: basis.date, label: basis.label, cost: cost, isTotal: basis.isTotal)
            scaled.written = basis.written
            scaled.total = basis.total.map(converted)
            scaled.units = basis.units.map { $0 / units }
            return scaled
        }
        guard let amount = posting.amount else { return result }
        let canonical = converted(amount)
        result.amount = canonical
        guard units != 1 else { return result }
        result.written.amount = places[canonical.commodity] ?? 0
        if case let .perUnit(price) = result.price {
            let exact = canonical.quantity * units == amount.quantity
            let cost = price * (exact ? units : abs(amount.quantity))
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
