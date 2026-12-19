import Foundation

/// An account's type as hledger 2.0 knows it: the five standard types and the
/// five subtypes it separates out of them.
///
/// `AccountType` stays the grouping every report uses, and this is the finer
/// reading beside it, for a caller that needs to tell a bank account from a
/// house, or a realised gain from other revenue. `base` is the `AccountType`
/// each one is reported under. The raw value is hledger's long name, which a
/// `type:` tag may spell in place of the one-letter `code`.
public enum DetailedAccountType: String, Sendable, Codable, Hashable, CaseIterable {
    case asset = "Asset"
    case liability = "Liability"
    case equity = "Equity"
    case revenue = "Revenue"
    case expense = "Expense"
    /// Liquid assets, such as a bank or cash account. A subtype of asset.
    case cash = "Cash"
    /// The equity account commodity conversions post to. A subtype of equity.
    case conversion = "Conversion"
    /// Realised capital gains and losses. A subtype of revenue.
    case gain = "Gain"
    /// Accumulated unrealised capital gains. A subtype of equity.
    case unrealisedGain = "UnrealisedGain"
    /// Where hledger books a transaction's tolerated imbalance. A subtype of
    /// equity.
    case imbalance = "Imbalance"

    /// The `AccountType` this type is reported under.
    public var base: AccountType {
        switch self {
        case .asset, .cash: .asset
        case .liability: .liability
        case .equity, .conversion, .unrealisedGain, .imbalance: .equity
        case .revenue, .gain: .revenue
        case .expense: .expense
        }
    }

    /// The base type this one is a subtype of, as a detailed type, or the
    /// type itself when it is one of the five base types: `.asset` for
    /// `.cash` and for `.asset`.
    var parent: DetailedAccountType {
        DetailedAccountType(rawValue: base.rawValue.capitalized) ?? self
    }

    /// The one letter hledger writes the type as, in a `type:` tag and in a
    /// `type:` query.
    public var code: Character {
        switch self {
        case .asset: "A"
        case .liability: "L"
        case .equity: "E"
        case .revenue: "R"
        case .expense: "X"
        case .cash: "C"
        case .conversion: "V"
        case .gain: "G"
        case .unrealisedGain: "U"
        case .imbalance: "M"
        }
    }

    /// Reads a `type:` tag's value, a code, a long name or one of the other
    /// spellings hledger 2.0 takes, in any case, or returns `nil` for one it
    /// refuses.
    init?(tagValue: some StringProtocol) {
        let value = tagValue.lowercased()
        if let match = Self.allCases.first(where: {
            value == String($0.code).lowercased() || value == $0.rawValue.lowercased()
        }) {
            self = match
        } else if let match = Self.otherSpellings[value] {
            self = match
        } else {
            return nil
        }
    }

    /// The spellings beyond the code and the long name that hledger 2.0
    /// reads in a `type:` tag, lowercased. Its error message lists only the
    /// codes and long names, so these were found by trying them.
    private static let otherSpellings: [String: DetailedAccountType] = [
        "gains": .gain,
        "unrealised": .unrealisedGain,
        "unrealized": .unrealisedGain,
        "unrealizedgain": .unrealisedGain,
        "unrealised-gain": .unrealisedGain,
        "unrealized-gain": .unrealisedGain,
    ]

    /// The type the first `type:` tag in `lines` declares, as hledger reads
    /// an `account` line's comment and the comment lines under it, or `nil`
    /// when there is none. A later `type:` tag is not read at all.
    ///
    /// - Throws: `LedgerError.unreadableDirective` naming `directive` when
    ///   that tag names no type: hledger refuses the file over it, and kept
    ///   unread, the account would be reported under a type its author did
    ///   not mean.
    static func declared(in lines: [String], directive: String) throws -> DetailedAccountType? {
        guard let tag = lines.lazy.flatMap({ Tag.all(in: $0) }).first(where: { $0.name == "type" }) else { return nil }
        guard let type = DetailedAccountType(tagValue: tag.value) else {
            let names = allCases.map { String($0.code) } + allCases.map(\.rawValue)
            throw LedgerError.unreadableDirective(
                directive,
                reason: "invalid account type code \(tag.value), should be one of " + names.joined(separator: ", "),
            )
        }
        return type
    }

    /// The patterns hledger 2.0 infers a type from, in the order it tries
    /// them, as its manual lists them under "Account types". Each is matched
    /// against the whole account name, ignoring case. The conversion pattern
    /// follows the binary rather than the manual, which writes
    /// `(trad(e|ing)|conversion)s?`: hledger 2.0 types `equity:trades` as
    /// Conversion and `equity:tradings` and `equity:conversions` as Equity.
    static let namePatterns: [(pattern: NSRegularExpression, type: DetailedAccountType)] = [
        (#"^assets?(:.+)?:(cash|bank|che(ck|que?)(ing)?|savings?|current)(:|$)"#, .cash),
        (#"^assets?(:|$)"#, .asset),
        (#"^(debts?|liabilit(y|ies))(:|$)"#, .liability),
        (#"^equity:(trades?|trading|conversion)(:|$)"#, .conversion),
        (#"^equity:unreali[sz]ed([- ](capital[- ])?gains?)?(:|$)"#, .unrealisedGain),
        (#"^equity:imbalances?(:|$)"#, .imbalance),
        (#"^equity(:|$)"#, .equity),
        (#"^(income|revenue)s?:(capital[- ]?)?(gains?|loss(es)?)(:|$)"#, .gain),
        (#"^(income|revenue)s?(:|$)"#, .revenue),
        (#"^expenses?(:|$)"#, .expense),
    ].map { pattern, type in
        // The patterns are constants, so one that does not compile is a bug
        // here rather than anything a journal did.
        // swiftlint:disable:next force_try
        try! (NSRegularExpression(pattern: pattern, options: .caseInsensitive), type)
    }

    /// The type hledger infers from `name`, skipping the subtypes in
    /// `declaredSubtypes`, or `nil` when no pattern matches.
    ///
    /// hledger stops inferring a subtype once any account declares it and no
    /// account declares the base type above it, so that a journal declaring
    /// its one cash account does not also have every `assets:bank` it never
    /// meant counted as cash. Such an account falls
    /// through to the base type's pattern below. A parent's name never types
    /// an account its own name does not: every pattern ends at a `:` or the
    /// end of the name, so whatever matches a parent matches its children.
    static func inferred(
        from name: String, excluding declaredSubtypes: Set<DetailedAccountType> = [],
    ) -> DetailedAccountType? {
        let range = NSRange(name.startIndex..., in: name)
        return namePatterns.first { pattern, type in
            !declaredSubtypes.contains(type) && pattern.firstMatch(in: name, range: range) != nil
        }?.type
    }
}
