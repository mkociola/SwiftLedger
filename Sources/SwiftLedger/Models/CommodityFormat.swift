import Foundation

/// How one commodity's amounts are written in a particular journal: how many
/// digits follow the decimal mark (both the usual count and the most any one
/// amount carries), which characters divide the fraction and separate the digit
/// groups, whether the integer part carries those separators at all, which
/// side of the symbol a minus sign goes on, and which side of the number the
/// symbol itself goes on, with a space or without.
///
/// `Decimal` can answer none of it. It normalises its own scale on
/// construction (`Decimal(string: "1240.50")` and `Decimal(string: "1240.5")`
/// are the same value, exponent and all), and the parser reads the marks out of
/// the number and then hands on a value that remembers neither them nor the
/// scale. So an amount read back out of the model has no memory of the way it
/// was written, and a posting the caller rebuilt would be written `$1240.5`
/// where the user had `$1,240.50`, or `€1,500.00` where the user had
/// `€1.500,00`.
///
/// A journal answers all of it about itself, which is what this type
/// records. `JournalParser` watches how each commodity is written and hands
/// `Journal.commodityFormats` the house style it found; `JournalSerializer`
/// writes a rebuilt posting in that style. The style does not get the last
/// word on one thing: a grouped thousand with no fraction is never written
/// as the lone mark with three digits after it that reads back as one, so
/// `render` writes that one number ungrouped rather than a number that
/// changes value on its way back in. The two rules compose:
///
/// - a transaction nobody touched is replayed from `Transaction.sourceText`,
///   byte for byte, and never consults this at all;
/// - a transaction that was edited is re-rendered in the style the rest of the
///   file already uses, so the diff shows the edit and nothing else.
///
/// This lives on the journal rather than on `Amount` on purpose. An `Amount` is
/// a value that gets added, negated and rebuilt from parts all over a caller's
/// code — Balance's edit sheet takes a posting apart into a quantity and a
/// commodity and puts it back together on save — so formatting carried on the
/// amount would be dropped by exactly the edits that need it most. It would
/// also have to be kept out of `==`, `hash` and `Codable`, the way
/// `Transaction.sourceText` is, or `Journal.remove(_:)` would start matching on
/// how a number was typed. Keyed by commodity, none of that arises.
public struct CommodityFormat: Sendable, Codable, Hashable {
    /// How many digits to write after the decimal point, at minimum.
    ///
    /// A minimum, never a maximum: a value that needs more digits than this is
    /// written with all of them. Rounding an amount to a display style would
    /// change what the journal says, and a rounded posting can leave a
    /// transaction that no longer balances.
    public var fractionDigits: Int

    /// The most digits any single amount in this commodity was written with.
    ///
    /// `fractionDigits` answers "how should I write one of these" and is the
    /// most common count, or the most common among posting amounts when that
    /// is fewer. This answers "how precisely does this file speak
    /// about this commodity" and is the largest, which is a different question
    /// with a different consumer: a display that rounds every figure to the
    /// common case turns a `0.00123456 BTC` holding into `BTC0.00`, while a
    /// serializer that pads every amount to the largest turns a file of
    /// `$1,234.50` into one of `$1,234.500`.
    ///
    /// Neither is recoverable from a parsed `Decimal`, which normalises its own
    /// scale: `0.50000000 BTC` and `0.5 BTC` are one value, and only the parser
    /// ever sees which one the file wrote.
    ///
    /// Never less than `fractionDigits`; the initialiser raises it if asked for
    /// less.
    public var maxFractionDigits: Int

    /// Whether the integer part is written in three-digit groups separated by
    /// the group mark: `$1,234.50` rather than `$1234.50`.
    public var groupsThousands: Bool

    /// Where the minus sign goes on a negative amount whose commodity comes
    /// first: `-$50` when `true`, `$-50` when `false`.
    ///
    /// Both are valid and the parser reads either, so which one a file uses is
    /// the author's choice and not the library's to overturn. `true` is the
    /// default because it is what SwiftLedger has always written.
    public var signPrecedesCommodity: Bool

    /// The character that divides the fraction: `.` in `$1,240.50`, `,` in
    /// `€1.500,00`.
    ///
    /// Which one a file uses is the author's convention, the way the sign's
    /// placement is, and a journal whose every line writes `€12,50` should not
    /// get `€12.50` back the moment an entry is edited. `.` is the default
    /// because it is what SwiftLedger has always written, so a format nobody
    /// set still says what it always said.
    public var decimalMark: Character

    /// The character that separates the digit groups of the integer part:
    /// `,` in `$1,240.50`, `.` in `€1.500,00`, `'` in `CHF 1'240.50`, `_` in
    /// `1_240.50 EUR` and a space in `1 240,50 EUR`.
    ///
    /// The last three only ever group, as hledger 2.0 reads them, so a file
    /// that writes them gets them back on a rebuilt amount. Otherwise the mark
    /// is the counterpart of `decimalMark`, whichever of `.` and `,` does not
    /// divide, and that is what any other value set here becomes, so that no
    /// caller can build a format whose two marks are the same character,
    /// which writes `1.500.00` for fifteen hundred and is a number nothing
    /// reads back.
    public var groupMark: Character {
        get { onlyGroupingMark ?? (decimalMark == "," ? "." : ",") }
        set { onlyGroupingMark = Self.onlyGroupingMarks.contains(newValue) ? newValue : nil }
    }

    /// The group mark when it is one that never divides, `nil` when the mark
    /// is the counterpart of `decimalMark`.
    private var onlyGroupingMark: Character?

    private static let onlyGroupingMarks: Set<Character> = ["_", "'", " "]

    /// Which side of the number the file writes this commodity on: `true` for
    /// `$100`, `false` for `100 USD`, and `nil` when the file has written it
    /// beside no number: a commodity it only declares, one the caller is
    /// introducing, or the one its `D` line puts every bare number in.
    ///
    /// The serializer does not read this. An `Amount` says for itself where
    /// its commodity goes, and that is what gets written. This is for the
    /// caller about to build one: `Amount.init` has to be told, and guessing
    /// from the name (a symbol in front, a code behind) spells `100 €` and
    /// `USD 100` journals the other way from every amount already in them.
    /// The side most of the amounts that write the commodity put it on, prices
    /// and balance assertions included, a tie going behind the number, which
    /// is what `Amount.init` assumes when it is not told.
    public var commodityIsPrefix: Bool?

    /// Whether a commodity written in front is followed by a space: `USD 100`
    /// when `true`, `$100` when `false`.
    ///
    /// The space is no part of the commodity's name, so the parser drops it
    /// and this is the only record that the file writes one. Nothing to do
    /// with a commodity behind its number, which always gets a space. `false`
    /// is the default because it is what SwiftLedger has always written.
    public var separatesPrefixCommodity: Bool

    public init(
        fractionDigits: Int = 0,
        maxFractionDigits: Int = 0,
        groupsThousands: Bool = false,
        signPrecedesCommodity: Bool = true,
        decimalMark: Character = ".",
        groupMark: Character? = nil,
        commodityIsPrefix: Bool? = nil,
        separatesPrefixCommodity: Bool = false,
    ) {
        self.fractionDigits = fractionDigits
        self.maxFractionDigits = max(maxFractionDigits, fractionDigits)
        self.groupsThousands = groupsThousands
        self.signPrecedesCommodity = signPrecedesCommodity
        self.decimalMark = decimalMark
        self.commodityIsPrefix = commodityIsPrefix
        self.separatesPrefixCommodity = separatesPrefixCommodity
        if let groupMark { self.groupMark = groupMark }
    }

    /// The style to write a commodity in when the journal shows no example of
    /// it: an empty file, or a commodity the caller is introducing.
    ///
    /// Two decimal places for a commodity written as a symbol — `$`, `£`, `€` —
    /// because a symbol is a currency and a currency written `$12.5` reads as
    /// broken. Nothing for anything else: `USD` may well be a currency too, but
    /// `AAPL` and `BTC` are not, they are spelled the same way, and padding a
    /// share count to `10.00 AAPL` is worse than leaving it alone. One amount
    /// in the file settles it either way, and from then on inference decides.
    public static func `default`(for commodity: String) -> CommodityFormat {
        let isSymbol = !commodity.isEmpty && commodity.allSatisfy { !$0.isLetter && !$0.isNumber }
        return CommodityFormat(fractionDigits: isSymbol ? 2 : 0)
    }

    /// Renders an unsigned quantity in this style.
    ///
    /// The caller supplies the magnitude and writes the sign itself, so that a
    /// prefix commodity can put the sign where the journal puts it.
    public func render(_ magnitude: Decimal) -> String {
        // `Decimal.description` is the only locale-free rendering Foundation
        // offers: no grouping, no rounding, and every significant digit. It is
        // the raw material here, not the answer — the answer pads it.
        let plain = magnitude.description
        // Astronomically large or small values come back in exponent notation,
        // which has no integer and fraction part to pad or group. Nothing in a
        // journal reaches that range, and mangling one would be worse than
        // leaving it as the library has always written it.
        guard !plain.contains("e"), !plain.contains("E") else { return plain }

        var integerDigits = plain
        var fractionDigits = ""
        if let point = plain.firstIndex(of: ".") {
            integerDigits = String(plain[..<point])
            fractionDigits = String(plain[plain.index(after: point)...])
        }

        if fractionDigits.count < self.fractionDigits {
            fractionDigits += String(repeating: "0", count: self.fractionDigits - fractionDigits.count)
        }
        if groupsThousands {
            integerDigits = grouping(integerDigits, hasFraction: !fractionDigits.isEmpty)
        }
        guard !fractionDigits.isEmpty else { return integerDigits }
        return "\(integerDigits)\(decimalMark)\(fractionDigits)"
    }

    /// The integer part in digit groups, unless grouping it would write a
    /// lone mark with exactly three digits after it.
    ///
    /// A thousand with no fraction behind it would come out `1,000` or
    /// `1.000`, which hledger and this parser read as one where nothing is
    /// declared. The grouping is what makes the shape, so a number that would
    /// show one group and nothing else goes ungrouped, exactly as every number
    /// under a thousand in the same file does; two groups are unambiguous
    /// (`1,000,000` has no fraction to be), and so is any amount with a
    /// fraction, which writes both marks and says which is which. hledger
    /// prints such a number with a trailing decimal mark, `$1,000.`, which
    /// reads back the same way; the ungrouped form is what this library
    /// already wrote for a file grouping with the point (issue #83). A mark
    /// that only groups, `1_000` or `1 000`, has no other reading and keeps
    /// its group.
    private func grouping(_ digits: String, hasFraction: Bool) -> String {
        let grouped = Self.grouped(digits, by: groupMark)
        guard !hasFraction, onlyGroupingMark == nil, grouped.count(where: { $0 == groupMark }) == 1 else {
            return grouped
        }
        return digits
    }

    /// `1234567` → `1,234,567`, or `1.234.567` in a file that groups with `.`.
    private static func grouped(_ digits: String, by mark: Character) -> String {
        guard digits.count > 3 else { return digits }
        var reversed: [Character] = []
        for (offset, digit) in digits.reversed().enumerated() {
            if offset > 0, offset.isMultiple(of: 3) { reversed.append(mark) }
            reversed.append(digit)
        }
        return String(reversed.reversed())
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case fractionDigits, maxFractionDigits, groupsThousands, signPrecedesCommodity, decimalMark, groupMark
        case commodityIsPrefix, separatesPrefixCommodity
    }

    /// Written by hand for one reason: `Character` is not `Codable`, so the
    /// mark travels as the one-character string a file writes it as.
    ///
    /// A payload with no mark in it at all, which is every payload written
    /// before this property existed, decodes to the `.` those versions wrote,
    /// and so does a string that is not exactly one character. A value of some
    /// other type there is a payload that disagrees about what this field is,
    /// and that still throws. Where the commodity goes is absent from older
    /// payloads in the same way, and decodes to a format that does not say,
    /// and the group mark, which decodes to the counterpart of the decimal
    /// mark, the only one those versions wrote.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mark = try container.decodeIfPresent(String.self, forKey: .decimalMark)
        let group = try container.decodeIfPresent(String.self, forKey: .groupMark)
        try self.init(
            fractionDigits: container.decode(Int.self, forKey: .fractionDigits),
            maxFractionDigits: container.decode(Int.self, forKey: .maxFractionDigits),
            groupsThousands: container.decode(Bool.self, forKey: .groupsThousands),
            signPrecedesCommodity: container.decode(Bool.self, forKey: .signPrecedesCommodity),
            decimalMark: mark.flatMap { $0.count == 1 ? $0.first : nil } ?? ".",
            groupMark: group.flatMap { $0.count == 1 ? $0.first : nil },
            commodityIsPrefix: container.decodeIfPresent(Bool.self, forKey: .commodityIsPrefix),
            separatesPrefixCommodity: container.decodeIfPresent(Bool.self, forKey: .separatesPrefixCommodity) ?? false,
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fractionDigits, forKey: .fractionDigits)
        try container.encode(maxFractionDigits, forKey: .maxFractionDigits)
        try container.encode(groupsThousands, forKey: .groupsThousands)
        try container.encode(signPrecedesCommodity, forKey: .signPrecedesCommodity)
        try container.encode(String(decimalMark), forKey: .decimalMark)
        try container.encode(String(groupMark), forKey: .groupMark)
        try container.encodeIfPresent(commodityIsPrefix, forKey: .commodityIsPrefix)
        try container.encode(separatesPrefixCommodity, forKey: .separatesPrefixCommodity)
    }
}

extension CommodityFormat {
    /// How many fraction digits `render(_:)` writes `quantity` with. Counted
    /// off what `render` produces, so the balance check and the file cannot
    /// drift apart.
    func writtenFractionDigits(of quantity: Decimal) -> Int {
        let text = render(abs(quantity))
        guard let mark = text.lastIndex(of: decimalMark) else { return 0 }
        return text.distance(from: mark, to: text.endIndex) - 1
    }
}
