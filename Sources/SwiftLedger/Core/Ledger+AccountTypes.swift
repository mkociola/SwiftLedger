import Foundation

/// What the `account` lines of a journal's whole file tree declare: each
/// account's type and its tags, as hledger 2.0 reads them.
///
/// hledger reads every declaration before it types a single account, so one
/// written after the entries, or in an included file, types the accounts all
/// the same. The tags come from the line's comment and from the indented
/// comment lines straight under it. Within one declaration the first `type:`
/// tag counts. Where two lines declare one account, hledger 2.0 keeps the
/// type that comes later in `DetailedAccountType.allCases`, whichever line
/// comes first, and the tags of both count.
struct AccountDeclarations {
    private(set) var types: [String: DetailedAccountType] = [:]
    private(set) var tags: [String: [Tag]] = [:]
    /// The tags each commodity's `commodity` lines declare, which a posting
    /// in the commodity inherits as it inherits its account's.
    private(set) var commodityTags: [String: [Tag]] = [:]
    /// The `lots:` tag deciding how each commodity is tracked: the first
    /// one of the last `commodity` line writing one, as hledger 2.0 reads
    /// them, a later line replacing what an earlier one said.
    private(set) var commodityLots: [String: Tag] = [:]
    /// Every type some line declares, a type a later line outranks included.
    private var declared: Set<DetailedAccountType> = []
    /// The subtypes hledger no longer infers from names
    /// (`DetailedAccountType.inferred(from:excluding:)`): those some account
    /// declares while no account declares the base type above them.
    private var declaredSubtypes: Set<DetailedAccountType> = []
    /// The types worked out so far, shared by every copy of these
    /// declarations, which never change once read: a parse hands each
    /// entry its own copy, and typing an account by its name matches it
    /// against a pattern per type, so a memo each copy kept for itself
    /// was filled again for every entry.
    private let memo = Memo()

    private final class Memo: @unchecked Sendable {
        private let lock = NSLock()
        private var types: [String: DetailedAccountType?] = [:]

        subscript(name: String) -> DetailedAccountType?? {
            get { lock.withLock { types[name] } }
            set { lock.withLock { types[name] = newValue } }
        }
    }

    /// No declarations: every account is typed by its name.
    init() {}

    init(journal: Journal) {
        read(journal)
        for (line, tags) in CommodityAliases.commodityLines(of: journal) {
            let commodity = CommodityAliases.commodity(declaredBy: line).name
            commodityTags[commodity, default: []] += tags
            if let lots = tags.first(where: { $0.name == "lots" }) { commodityLots[commodity] = lots }
        }
        declaredSubtypes = declared.filter { $0.parent != $0 && !declared.contains($0.parent) }
    }

    /// Whether some account line declares a type or a `lots:` tag, which
    /// is what an entry holding a lot is balanced by (`LotContext`).
    var declaresAnything: Bool {
        !declared.isEmpty || tags.values.contains { $0.contains { $0.name == "lots" } }
    }

    private mutating func read(_ journal: Journal) {
        let parser = JournalParser()
        var inBlockComment = false
        // Each item is read in place: copying every entry out to find the
        // few declarations among them costs more than the rest of the walk.
        for offset in journal.items.indices {
            switch journal.items[offset] {
            // The parser keeps the lines of a block comment as directives,
            // but they are text: a `commodity` line there declares nothing.
            case let .directive(line) where inBlockComment || parser.isCommentBlockStart(line):
                inBlockComment = !parser.isCommentBlockEnd(line)
            case let .include(included): included.journals.forEach { read($0) }
            case let .accountDirective(directive):
                let lines = [directive.comment ?? ""] + Self.indentedComments(after: offset, in: journal.items)
                let written = lines.flatMap { Tag.all(in: $0) }
                tags[directive.name, default: []] += written
                // A type set in code is what its caller asked for; one read
                // from the file is the first `type:` tag the lines write. A
                // tag naming no type refuses the file, so never gets here.
                let coded = directive.type.flatMap { DetailedAccountType(rawValue: $0.rawValue.capitalized) }
                let tagged = try? DetailedAccountType.declared(in: lines, directive: "")
                guard let type = coded ?? tagged ?? nil else { continue }
                declared.insert(type)
                types[directive.name] = types[directive.name].map { Self.higherRanked($0, type) } ?? type
            default: continue
            }
        }
    }

    /// Of two types one account is declared with, the one hledger 2.0 keeps.
    private static func higherRanked(_ lhs: DetailedAccountType, _ rhs: DetailedAccountType) -> DetailedAccountType {
        let order = DetailedAccountType.allCases
        return (order.firstIndex(of: lhs) ?? 0) > (order.firstIndex(of: rhs) ?? 0) ? lhs : rhs
    }

    /// The indented `;` comment lines straight under the `account` line at
    /// `offset`. hledger reads tags from those alone: a subdirective, a `#`
    /// or `*` comment line, or a line of nothing but spaces, ends them.
    private static func indentedComments(after offset: Int, in items: [JournalItem]) -> [String] {
        var lines: [String] = []
        for item in items.dropFirst(offset + 1) {
            guard case let .comment(line) = item, line.isIndentedTagLine else { break }
            lines.append(line)
        }
        return lines
    }

    /// The account's type, decided by the first of these that gives one, as
    /// hledger's manual lists them: a declaration for the account, one for
    /// the nearest parent declaring a type, and the account's name.
    mutating func type(of name: String) -> DetailedAccountType? {
        if let known = memo[name] { return known }
        var candidate = name[...]
        var type: DetailedAccountType?
        while type == nil {
            type = types[String(candidate)]
            guard let colon = candidate.lastIndex(of: ":") else { break }
            candidate = candidate[..<colon]
        }
        type = type ?? DetailedAccountType.inferred(from: name, excluding: declaredSubtypes)
        memo[name] = type
        return type
    }

    /// The account's base type, `.unclassified` when it has none.
    mutating func baseType(of name: String) -> AccountType {
        type(of: name)?.base ?? .unclassified
    }

    /// The `lots:` tag deciding how `account` tracks lots, and the account
    /// writing it: the first one the account's own lines write, else the
    /// nearest parent's. hledger 2.0 keeps an account's first `lots:` tag,
    /// where of a commodity's lines the last one counts.
    func lotsTag(of account: String) -> (tag: Tag, account: String)? {
        var name = account[...]
        while true {
            if let tag = tags[String(name)]?.first(where: { $0.name == "lots" }) { return (tag, String(name)) }
            guard let colon = name.lastIndex(of: ":") else { return nil }
            name = name[..<colon]
        }
    }

    /// The tags the account and every parent above it declare, parents
    /// first, as a posting to the account inherits them.
    func tags(of name: String) -> [Tag] {
        var result: [Tag] = []
        var prefix = ""
        for part in name.split(separator: ":", omittingEmptySubsequences: false) {
            prefix += prefix.isEmpty ? String(part) : ":" + part
            result += tags[prefix] ?? []
        }
        return result
    }
}

public extension Ledger {
    /// The account's type as hledger 2.0 decides it: a `type:` tag on its
    /// `account` line or on an indented comment line under it, a type set on
    /// an `AccountDirective` in code, the same for its nearest typed parent,
    /// or else its name, by the patterns `DetailedAccountType` lists. `nil`
    /// when none of these gives one.
    ///
    /// The declarations of every file the journal includes count, wherever
    /// they are written. `Account.type` in `accounts`, and every report
    /// grouping accounts by type, is this type's `base`.
    func detailedType(of accountName: String) -> DetailedAccountType? {
        detailedTypes(of: [accountName])[accountName]
    }

    /// `detailedType(of:)` for many accounts at once, keyed by name, an
    /// account with no type left out. The declarations are read once for
    /// all of them, where asking account by account reads the whole file
    /// tree each time.
    func detailedTypes(of accountNames: some Sequence<String>) -> [String: DetailedAccountType] {
        var declarations = AccountDeclarations(journal: journal)
        var types: [String: DetailedAccountType] = [:]
        for name in accountNames {
            types[name] = declarations.type(of: name)
        }
        return types
    }
}
