import Foundation

/// Watches how a journal is written, so that the serializer can write a
/// rebuilt transaction the same way, and keeps what its directives declare, so
/// that the parser can read the one number shape that cannot read itself.
///
/// Two things, both lost by the time parsing is done. The parser feeds it the
/// raw text of every amount it reads — posting amounts, `@` prices and `= `
/// balance assertions alike — before that text becomes a `Decimal` and loses
/// its shape; and the column each posting's amount field starts at, before the
/// line is discarded. What comes out is one `CommodityFormat` per commodity the
/// file mentions, and the column the file lines its amounts up at.
struct JournalStyleCollector {
    /// The `alias` and `apply account` lines in force, which decide the
    /// account a posting written here is booked under.
    var accountNames = AccountNameRewrites()
    /// The commodity aliases the whole file tree declares (`CommodityAliases`).
    var commodityAliases = CommodityAliases()
    /// What the whole file tree declares about lots and accounts, which an
    /// entry holding a lot is balanced by (`LotContext`).
    var lots = LotContext()
    /// The accounts the file's automated (`=`) rules post to, booked as an
    /// entry's posting there would be, which no balance assignment may name
    /// (`JournalParser.requireNoAssignmentToRuleAccount`).
    var ruleAccounts: Set<String> = []
    /// Where the search for the block an indented line belongs to stands
    /// in the lines being read (`JournalParser.BlockScan`).
    var blockScan = JournalParser.BlockScan()
    /// The number of fraction digits seen for a commodity, and how often.
    private var fractionDigitCounts: [String: [Int: Int]] = [:]
    /// The same count over posting amounts alone, leaving out prices and
    /// balance assertions.
    private var postedFractionDigitCounts: [String: [Int: Int]] = [:]
    /// Per commodity: amounts large enough to show grouping that used a
    /// separator, and amounts large enough that did not.
    private var separated: [String: Int] = [:]
    private var unseparated: [String: Int] = [:]
    /// Per commodity, and only for the prefix style where the question arises:
    /// negative amounts written `-$50`, and negative amounts written `$-50`.
    private var signFirst: [String: Int] = [:]
    private var signAfterCommodity: [String: Int] = [:]
    /// Per commodity: amounts written with it in front of the number, those of
    /// them that left a space between the two, and amounts written with it
    /// behind.
    private var prefixed: [String: Int] = [:]
    private var spacedPrefix: [String: Int] = [:]
    private var suffixed: [String: Int] = [:]
    /// Per commodity: how many of its amounts wrote each decimal mark, and
    /// how many of its grouped amounts grouped with each group mark.
    private var decimalMarks: [String: [Character: Int]] = [:]
    private var groupMarks: [String: [Character: Int]] = [:]
    /// What a `D` or `commodity` directive states for a commodity outright.
    private struct DeclaredStyle {
        var fractionDigits: Int
        var groupsThousands: Bool
        var groupMark: Character?
    }

    /// Styles a `D` or `commodity` directive states outright.
    private var declared: [String: DeclaredStyle] = [:]
    /// The sample amount of the latest `D` line, kept for the commodity it
    /// names and the side it wrote it on, which is what a bare number below
    /// the line is in, as hledger reads it. `nil` above any `D` line, and
    /// below one whose sample is itself bare, where a bare number is in no
    /// commodity at all.
    private(set) var defaultCommodity: Amount?
    /// The decimal places the latest `D` line's sample writes, which a bare
    /// number below it counts toward its entry's places as well as its own,
    /// as hledger 2.0 styles it (`JournalParser.calculatedAmount`).
    private(set) var defaultCommodityPlaces = 0
    /// The decimal mark each kind of directive has declared for reading, as of
    /// the line the parser is on. See `declaredDecimalMark(for:)` for how the
    /// three rank.
    private(set) var decimalMarkDirective: Character?
    private var commodityDirectiveMarks: [String: Character] = [:]
    private var defaultCommodityMark: Character?
    /// The column each posting's amount field began at, and each one ended at,
    /// with how often — the two conventions, counted against each other.
    private var amountStarts: [Int: Int] = [:]
    private var amountEnds: [Int: Int] = [:]
    /// The leading whitespace each posting line was written with, and how often.
    private var indents: [String: Int] = [:]

    /// Records how one amount was written.
    ///
    /// `shape` comes from the scan that read the amount, rather than from a
    /// second look at the text: only the parser knows whether the `.` in
    /// `1.000,00` grouped the thousands or divided the fraction, and a
    /// collector that guessed would record a style the file never used.
    /// `raw` is the amount exactly as the file has it, commodity symbol and
    /// all, which is all that is left to read the sign's placement out of.
    /// `amount` is what the parser made of it, so that the two always agree on
    /// which commodity was written and which way round it was. `posted` is
    /// true for a posting's own amount and false for a price or an assertion.
    mutating func observe(_ raw: String, shape: NumberShape, as amount: Amount, posted: Bool) {
        let commodity = amount.commodity
        fractionDigitCounts[commodity, default: [:]][shape.fractionDigits, default: 0] += 1
        if posted {
            postedFractionDigitCounts[commodity, default: [:]][shape.fractionDigits, default: 0] += 1
        }
        if shape.canShowGrouping {
            if shape.usesSeparator {
                separated[commodity, default: 0] += 1
            } else {
                unseparated[commodity, default: 0] += 1
            }
        }
        // One amount, one vote on the marks, however many of them it wrote:
        // `1.000,00` shows both and still counts once.
        if let mark = Self.decimalMark(of: shape) {
            decimalMarks[commodity, default: [:]][mark, default: 0] += 1
        }
        if let mark = shape.groupMark {
            groupMarks[commodity, default: [:]][mark, default: 0] += 1
        }
        if amount.commodityIsPrefix {
            prefixed[commodity, default: 0] += 1
            // The parser took the space off the name, and the quotes it may
            // have been written in, so the text is the only place left that
            // shows one was written. The quoted form is looked for first,
            // since inside the quotes the name is followed by a quote.
            let symbol = raw.contains("\"") ? raw.range(of: "\"\(commodity)\"") : raw.range(of: commodity)
            if let end = symbol?.upperBound, end < raw.endIndex, raw[end].isWhitespace {
                spacedPrefix[commodity, default: 0] += 1
            }
        } else if !commodity.isEmpty, raw.contains(commodity) {
            // A bare number writes its commodity on neither side, whether a
            // `D` line named one or not, so it casts no vote. Without the
            // check, the empty name is found in every text.
            suffixed[commodity, default: 0] += 1
        }
        // Only a negative amount with its commodity in front can show which
        // side the sign goes on. `-1500.00 EUR` has nowhere else to put it.
        if amount.commodityIsPrefix, amount.quantity < 0 {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("-") || trimmed.hasPrefix("+") {
                signFirst[commodity, default: 0] += 1
            } else {
                signAfterCommodity[commodity, default: 0] += 1
            }
        }
    }

    /// Records the style a directive states for a commodity, written the way
    /// ledger writes one, as a sample amount: `D $1,000.00`. `isDefault` is
    /// true for a `D` directive, which names the file's default commodity as
    /// well as a style; see `defaultCommodity`.
    ///
    /// A declaration says nothing about where a minus sign goes, so that stays
    /// with whatever the file's own amounts show. A sample with one mark is
    /// read as any amount is, as the decimal mark where nothing is declared
    /// above it, and declares the mark it was read with, for writing and for
    /// reading both: `D 1.000 EUR` declares the point and `D 1,000 EUR` the
    /// comma, as they do in hledger, so `12,50 EUR` below the first is twelve
    /// hundred and fifty in both tools.
    mutating func declare(_ shape: NumberShape, as amount: Amount, isDefault: Bool) {
        let commodity = amount.commodity
        let mark = Self.decimalMark(of: shape)
        declared[commodity] = DeclaredStyle(
            fractionDigits: shape.fractionDigits,
            groupsThousands: shape.usesSeparator,
            groupMark: shape.groupMark,
        )
        if isDefault {
            defaultCommodity = commodity.isEmpty ? nil : amount
            defaultCommodityPlaces = shape.fractionDigits
        }
        // A sample that names no mark leaves the reading marks as they were.
        // The parser refuses such a sample before it gets here, as hledger
        // does, so this only keeps a caller that did not from clearing them.
        guard let mark else { return }
        if isDefault {
            defaultCommodityMark = mark
        } else if !commodity.isEmpty || defaultCommodityMark == nil {
            // hledger 2.0 reads bare numbers by the first of a `D` line and
            // a `commodity` line with no symbol: below `D`, the latter
            // changes no mark, the default commodity's included.
            commodityDirectiveMarks[commodity] = mark
        }
    }

    /// Records a `decimal-mark` directive.
    mutating func declareDecimalMark(_ mark: Character) {
        decimalMarkDirective = mark
    }

    /// A collector holding what this one's directives declare and nothing it
    /// observed, for reading a file an `include` line names.
    ///
    /// hledger reads an included file under the `alias`, `apply account`,
    /// `commodity`, `D` and `decimal-mark` lines in force at the `include`
    /// line, so those go with it. The amounts, columns and indents seen so far
    /// describe how the including file is written, and the included one has a
    /// layout of its own to learn from scratch.
    var declarations: JournalStyleCollector {
        var copy = JournalStyleCollector()
        copy.accountNames = accountNames
        copy.commodityAliases = commodityAliases
        copy.lots = lots
        copy.declared = declared
        copy.defaultCommodity = defaultCommodity
        copy.defaultCommodityPlaces = defaultCommodityPlaces
        copy.decimalMarkDirective = decimalMarkDirective
        copy.commodityDirectiveMarks = commodityDirectiveMarks
        copy.defaultCommodityMark = defaultCommodityMark
        return copy
    }

    /// Takes the decimal marks `child`'s `commodity` lines declare, `child`
    /// being the collector an included file was read with, started from this
    /// one's `declarations`.
    ///
    /// hledger reads every `commodity` line in parse order, whichever file it
    /// is in, so one in an included file declares the mark for the including
    /// file below its `include` line and for the files included after it,
    /// and a later one in either replaces it. A `decimal-mark`, `D`, `alias`,
    /// `apply account` or `Y` line stays in its file, so nothing else comes
    /// back.
    mutating func adoptCommodityDeclarations(of child: JournalStyleCollector) {
        commodityDirectiveMarks = child.commodityDirectiveMarks
    }

    /// The decimal mark the file has declared for an amount in `commodity` by
    /// this point in it, or `nil` when no directive has spoken.
    ///
    /// This is what every lone mark below the directive is read against: the
    /// declared mark divides, and any other mark groups whatever follows it;
    /// see `JournalParser.scanNumber`. Three directives can speak, and hledger
    /// ranks them rather than taking the latest: `decimal-mark` outranks a
    /// `commodity` directive, which outranks `D`, whichever order they were
    /// written in. Within a level the latest line counts, so a second
    /// `decimal-mark` replaces the first and a second `D` names a new default
    /// commodity, taking the old one's mark with it. `decimal-mark` names no
    /// commodity and reaches all of them, and so does `D`: hledger reads every
    /// commodity without a declaration of its own by the default commodity's
    /// marks. A bare number, `nil` here, is in no commodity of its own,
    /// whatever `D` later puts it in, so no `commodity` directive for a
    /// symbol reaches it, not even one for the commodity `D` names; one that
    /// declares a number with no symbol, `commodity 1,000.00`, does, above
    /// a `D` line below it. Below a `D` line, such a directive declares no
    /// mark at all (`declare(_:as:isDefault:)`).
    func declaredDecimalMark(for commodity: String?) -> Character? {
        decimalMarkDirective ?? commodityDirectiveMarks[commodity ?? ""] ?? defaultCommodityMark
    }

    /// This collector with no default commodity, for reading the sample of
    /// a `commodity` or `format` line: hledger 2.0 puts a bare sample in no
    /// commodity, though it puts a bare amount in the one `D` names.
    var withoutDefaultCommodity: JournalStyleCollector {
        var copy = self
        copy.defaultCommodity = nil
        return copy
    }

    /// Records where a posting line's amount field began and ended.
    ///
    /// Only postings that write an amount say anything: an elided leg has no
    /// field to line up, and counting it would drag the answer toward zero.
    mutating func observeAmountField(start: Int, end: Int) {
        amountStarts[start, default: 0] += 1
        amountEnds[end, default: 0] += 1
    }

    /// How this file lines its amounts up, or `nil` when no posting showed —
    /// a journal built in code, or one whose every posting elides its amount.
    ///
    /// Both conventions are measured and the better-agreeing one wins. A file
    /// that ends its amounts at one column has as many agreeing ends as it has
    /// postings while its starts scatter by the width of each sign, and the
    /// reverse holds for a file SwiftLedger itself wrote. Ties go to `.start`,
    /// which is what this library has always produced.
    ///
    /// Within a convention it is the most common column, not the first or the
    /// widest: a file is allowed one long account name that pushes its own
    /// amount past the rest without that becoming the file's margin.
    var amountAlignment: AmountAlignment? {
        let start = Self.mode(amountStarts)
        let end = Self.mode(amountEnds)
        switch (start, end) {
        case (nil, nil): return nil
        case let (start?, nil): return .start(column: start.column)
        case let (nil, end?): return .end(column: end.column)
        case let (start?, end?):
            return end.count > start.count ? .end(column: end.column) : .start(column: start.column)
        }
    }

    /// The most common column and how many postings agreed on it.
    private static func mode(_ counts: [Int: Int]) -> (column: Int, count: Int)? {
        counts
            .max { lhs, rhs in lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key < rhs.key }
            .map { (column: $0.key, count: $0.value) }
    }

    /// Records the whitespace a posting line is indented with, verbatim, so a
    /// file written with two spaces or with tabs is not re-indented to four.
    mutating func observeIndent(_ indent: String) {
        guard !indent.isEmpty else { return }
        indents[indent, default: 0] += 1
    }

    /// The indent this file writes its postings with, or `nil` when it showed
    /// none. The most common one, ties going to the wider.
    var postingIndent: String? {
        indents.max { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key.count < rhs.key.count
        }?.key
    }

    /// The house style for every commodity the journal mentions.
    var formats: [String: CommodityFormat] {
        var result: [String: CommodityFormat] = [:]
        for (commodity, counts) in fractionDigitCounts {
            // A commodity that is posted is written no longer than its
            // postings write it. A rate carries more digits than the money it
            // converts, and a journal of `33.33 EUR @ 1.0837 USD` against
            // `-36.12 USD` that let the rates vote would write a rebuilt cash
            // leg as `-36.1200 USD`, at which the entry no longer balances.
            //
            // Posted amounts lower the count and never raise it. Often only
            // a few are written: a journal that elides its cash legs has none
            // until a rebuild writes one remainder out in full, and that one
            // `-36.119721 USD` would otherwise become the house style and pad
            // every rate after it. Raising the count is also the unsafe
            // direction, since an entry is held to the digits it is written
            // in and more of them can refuse a rebuild that used to pass.
            let overall = Self.mostCommon(counts)
            let posted = postedFractionDigitCounts[commodity].map(Self.mostCommon) ?? overall
            let inFront = prefixed[commodity] ?? 0
            let spaced = spacedPrefix[commodity] ?? 0
            let behind = suffixed[commodity] ?? 0
            result[commodity] = CommodityFormat(
                fractionDigits: min(posted, overall),
                maxFractionDigits: counts.keys.max() ?? 0,
                groupsThousands: Self.groups(
                    separated: separated[commodity] ?? 0,
                    unseparated: unseparated[commodity] ?? 0,
                ),
                // Ties, and files with no negative prefixed amount at all, keep
                // the placement SwiftLedger has always written.
                signPrecedesCommodity: (signFirst[commodity] ?? 0) >= (signAfterCommodity[commodity] ?? 0),
                // The mark the amounts were read with, and so the one a
                // rebuilt amount among them is written with. A settled
                // amount votes by the mark the directive above it read it
                // with, so a declaration speaks here through its amounts;
                // only where none voted, in a file of `€1000` under
                // `decimal-mark ,`, does it speak for itself, since an
                // eighth written `€1.125` there came back as eleven hundred
                // odd. One answer for the whole file: a rebuilt entry is
                // written by the directive in force where it stands
                // (`JournalSerializer`, issue #80), which differs from this
                // in a file that switches marks part way through.
                decimalMark: decimalMarks[commodity].map(Self.mostCommonMark)
                    ?? declaredDecimalMark(for: commodity) ?? ".",
                // `CommodityFormat` keeps only a mark that never divides,
                // `CHF 1'000.00`, and writes the counterpart of the decimal
                // mark for any other.
                groupMark: groupMarks[commodity].flatMap(Self.mostCommonGroupMark),
                // A tie goes behind the number, where `Amount.init` puts a
                // commodity it is told nothing about, and a commodity written
                // on neither side has shown none. The space has to win
                // outright, since writing none is the default.
                commodityIsPrefix: inFront + behind == 0 ? nil : inFront > behind,
                separatesPrefixCommodity: spaced > inFront - spaced,
            )
        }
        // A declaration is the user stating their house style rather than the
        // parser guessing it from what they happened to type, so it wins —
        // including for a commodity no posting in the file uses yet.
        for (commodity, stated) in declared {
            // Everything a declaration does not state is left to the amounts:
            // where the sign goes, where the commodity goes, and whether a
            // space follows it. The last two are unknown for a commodity that
            // has no amounts, and its mark is the one its declaration states,
            // as above; a commodity with amounts keeps theirs.
            var merged = result[commodity]
                ?? CommodityFormat(decimalMark: declaredDecimalMark(for: commodity) ?? ".")
            merged.fractionDigits = stated.fractionDigits
            // A declaration states how to write one, not how precisely the
            // file actually speaks, so it can raise the observed maximum but
            // never lower it.
            merged.maxFractionDigits = max(merged.maxFractionDigits, stated.fractionDigits)
            merged.groupsThousands = stated.groupsThousands
            if let mark = stated.groupMark { merged.groupMark = mark }
            result[commodity] = merged
        }
        return result
    }
}
