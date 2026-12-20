import Foundation

/// The `alias` and `apply account` lines in force at a point of a journal,
/// and what they make of an account name written there.
///
/// hledger books a posting, and declares an `account` line, under the name
/// these directives give it rather than the one the line writes: under
/// `apply account Personal` the line `Expenses:Rent` posts to
/// `Personal:Expenses:Rent`, and under `alias checking = Assets:Checking` the
/// line `checking` posts to `Assets:Checking`. Read as written, every such
/// posting landed in an account of its own, typed `.unclassified`, and
/// missed every report (issue #44).
///
/// The file keeps the name it wrote, so the parser records that name beside
/// the booked one and the serializer writes it back (`spelling(of:written:)`).
/// It lives on `JournalStyleCollector` because that is what
/// `JournalParser.declare(at:in:into:year:)` keeps for the parser and the
/// serializer alike, so both read the directives in force where an entry
/// stands the same way.
struct AccountNameRewrites {
    /// One `alias` line.
    enum Alias {
        /// `alias OLD = NEW`: the name `OLD`, and every name under it.
        case name(old: String, new: String)
        /// `alias /PATTERN/ = NEW`, with `NEW` already turned into a template,
        /// and the first group `NEW` names that the pattern does not have.
        case pattern(NSRegularExpression, template: String, missingGroup: Int?)

        func rewrite(_ name: String) -> String {
            switch self {
            case let .name(old, new):
                if name == old { return new }
                return name.hasPrefix(old + ":") ? new + name.dropFirst(old.count) : name
            case let .pattern(regex, template, _):
                let range = NSRange(name.startIndex..., in: name)
                return regex.stringByReplacingMatches(in: name, range: range, withTemplate: template)
            }
        }
    }

    /// Every `alias` line since the last `end aliases`, the oldest first.
    var aliases: [Alias] = []
    /// The names of the `apply account` blocks open here, the outermost first.
    var parents: [String] = []

    /// The account a name written here is booked under, as hledger 2.0 reads
    /// it: every alias rewrites the name the line wrote, the latest first and
    /// each one the result of the one before it, and then the open blocks'
    /// names go in front, outermost first. hledger 1 put the names in front
    /// first and let the aliases see them, so an alias inside a block had to
    /// name the prefixed account; 2.0 reads such a file differently, and is
    /// the reference (issue #151). An alias that rewrites the name to nothing
    /// leaves the blocks' names alone, with no `:` after them, and no name at
    /// all outside a block, as hledger 2.0 books both. A name in parentheses
    /// or brackets, whether the line wrote it inside a virtual posting's,
    /// `((x))`, or an alias wrapped it, `alias a=(x)`, is the bare name inside
    /// every pair, the aliases rewriting the bare one, as hledger 2.0 books
    /// it, the posting keeping the kind its line wrote.
    func booked(_ name: String) -> String {
        let bare = Transaction.unwrapped(name)
        let aliased = aliases.isEmpty ? bare : Transaction.unwrapped(aliases.reversed().reduce(bare) { $1.rewrite($0) })
        guard !parents.isEmpty else { return aliased }
        return (parents + (aliased.isEmpty ? [] : [aliased])).joined(separator: ":")
    }

    /// Refuses `name` when an alias that rewrites it names a group its
    /// pattern does not have, as hledger 2.0 refuses it once the alias
    /// applies, and not before: an alias that rewrites nothing does no harm.
    func requireGroups(booking name: String) throws {
        // With no alias in force nothing rewrites the name, and most
        // postings are read so: it is not unwrapped only to be let go.
        guard !aliases.isEmpty else { return }
        var current = Transaction.unwrapped(name)
        for alias in aliases.reversed() {
            let range = NSRange(current.startIndex..., in: current)
            if case let .pattern(regex, _, missing?) = alias, regex.firstMatch(in: current, range: range) != nil {
                throw LedgerError.invalidAccountName(
                    current, reason: "an account alias applied to it names group \\\(missing), which its pattern lacks",
                )
            }
            current = alias.rewrite(current)
        }
    }

    /// What to write here for an account booked as `name`: the name the file
    /// wrote it under, when there is one and it still books `name` here, or
    /// else the name without the open blocks' prefix, or the name itself.
    ///
    /// The written name is what keeps a rebuilt entry in the file's own
    /// vocabulary. It may not book `name` where the entry now stands, after
    /// an edit moved it past `end aliases`, and a posting built in code has
    /// none: written as booked under `apply account Personal`, its
    /// `Personal:Expenses:Food` came back from the next parse as
    /// `Personal:Personal:Expenses:Food`. An alias cannot be undone in
    /// general, so a name no spelling books here is written as `written`, or
    /// as booked, and reads back as whatever the directives make of it.
    ///
    /// A lot subaccount books its parent, so a written
    /// `Assets:{2026-01-15, $50}` still spells `Assets`; which lot it names
    /// is for `JournalSerializer` to weigh against the posting's own.
    func spelling(of name: String, written: String?) -> String {
        let prefix = parents.map { $0 + ":" }.joined()
        let unprefixed = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : nil
        return [written, unprefixed, name].compactMap(\.self).first { spelled in
            let account = booked(spelled)
            return (Transaction.lotSubaccount(of: account)?.parent ?? account) == name
        } ?? written ?? name
    }
}

extension JournalParser {
    /// Reads an `alias`, `end aliases`, `apply account` or `end apply account`
    /// line at the margin into `names`, and leaves any other line alone.
    ///
    /// hledger refuses an alias with no `=`, one whose pattern does not
    /// compile, an `apply account` line with no name, with two spaces or
    /// tabs in a row in it or one after it, or whose name has an empty part, and
    /// an `end apply account` with no block open, and so does this, with
    /// `LedgerError.unreadableDirective`: kept as a line nobody reads, each
    /// would leave every posting below it booked under a name hledger does
    /// not book it under. The line itself is kept verbatim like any other
    /// directive. One colon after the block's name is dropped, as hledger
    /// 2.0 drops it, so `apply account Assets:` puts `Assets` in front and
    /// not an empty part. hledger reads `end aliases` and `end apply
    /// account` with any word run on after the keyword, and so does this.
    func declareAccountNames(from line: String, into names: inout AccountNameRewrites) throws {
        let words = line.split(whereSeparator: \.isWhitespace)
        switch (words.first ?? "", words.dropFirst().first ?? "") {
        case ("alias", _):
            try names.aliases.append(Self.alias(from: line.dropFirst("alias".count), line: line))
        case let ("end", kind) where kind.hasPrefix("aliases"):
            names.aliases = []
        case ("apply", "account"):
            var parent = line.dropFirst("apply".count).drop(while: \.isWhitespace)
                .dropFirst("account".count).drop(while: \.isWhitespace)
            // hledger 2.0 reads a lone tab in the name as a space.
            guard !parent.isEmpty, parent.last?.isWhitespace == false,
                  parent.range(of: #"\s\s"#, options: .regularExpression) == nil
            else {
                throw LedgerError.unreadableDirective(line, reason: "it takes one account name")
            }
            // A `\r` inside it too, as in an `account` line.
            parent = Substring(parent.replacing(/[\t\r]/, with: " "))
            if parent.last == ":" { parent = parent.dropLast() }
            guard !Transaction.hasEmptyPart(parent) else {
                throw LedgerError.unreadableDirective(line, reason: Transaction.emptyPartRule)
            }
            names.parents.append(String(parent))
        case ("end", "apply") where words.dropFirst(2).first?.hasPrefix("account") == true:
            guard names.parents.popLast() != nil else {
                throw LedgerError.unreadableDirective(line, reason: "no apply account block is open")
            }
        default:
            return
        }
    }

    /// Reads what follows the `alias` keyword: `OLD = NEW`, or `/PATTERN/ =
    /// NEW`, where the pattern ends at the first `/` no backslash escapes,
    /// as hledger 2.0 ends it, so `/a/b/=c` is refused. The pattern is a POSIX
    /// one, read as a query's is (`Pattern.icu(posix:)`), so `\d` in it is
    /// the letter `d`, as hledger reads it.
    private static func alias(from rest: Substring, line: String) throws -> AccountNameRewrites.Alias {
        let rest = rest.drop { $0 == " " || $0 == "\t" }
        let unreadable = { LedgerError.unreadableDirective(line, reason: $0) }
        if rest.first == "/" {
            let body = rest.dropFirst()
            // The pattern ends at the first `/` no backslash escapes, and an
            // `=` has to follow it.
            var close = body.startIndex
            while close < body.endIndex, body[close] != "/" {
                let escapes = body[close] == "\\" && body.index(after: close) < body.endIndex
                close = body.index(close, offsetBy: escapes ? 2 : 1)
            }
            let after = close < body.endIndex ? body[body.index(after: close)...].drop { $0 == " " || $0 == "\t" } : ""
            guard after.first == "=" else { throw unreadable("it takes /PATTERN/ = NEW") }
            guard let pattern = try? Pattern.icu(posix: String(body[..<close])),
                  let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            else { throw unreadable("its pattern is not a regular expression") }
            // The replacement runs to the end of the line, spaces after it
            // included. hledger writes a group `\1`, where a template writes
            // `$1` and reads `\` and `$` as its own, so both are escaped first.
            // The group is every digit after the backslash, as hledger reads
            // `\10`: a number past the pattern's groups, or past `Int`, is
            // refused, and one within them is a group the template's `$10`
            // reads whole too.
            let replacement = after.dropFirst().drop { $0 == " " || $0 == "\t" }
            let groups = replacement.matches(of: /\\(\d+)/).map { Int($0.output.1) ?? .max }
            let template = NSRegularExpression.escapedTemplate(for: String(replacement))
                .replacingOccurrences(of: #"\\\\(\d+)"#, with: "\\$$1", options: .regularExpression)
            return .pattern(regex, template: template, missingGroup: groups.first { $0 > regex.numberOfCaptureGroups })
        }
        let equals = rest.firstIndex(of: "=")
        // hledger takes a `\r` off either end of both names, as it takes a
        // space off.
        let old = rest[..<(equals ?? rest.startIndex)].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let equals, !old.isEmpty else { throw unreadable("it takes OLD = NEW") }
        return .name(old: old, new: rest[rest.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
