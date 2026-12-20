// MARK: - The type a directive declares

import Foundation

extension AccountDirective {
    /// The comment is the one place a directive's type lives, since it is
    /// what the line is written from and what the next read takes the type
    /// from. A directive kept its type beside the comment once, and the
    /// serializer never wrote it, so the account lost its type as soon as
    /// `LedgerManager` read the saved file back (issue #165).
    ///
    /// A type given to `init` is written into the comment as a `type:` tag
    /// with the type's one-letter code, in front of the rest, because hledger
    /// 2.0 reads the first `type:` tag of a declaration and the caller's type
    /// has to be that one. A first tag already naming the type, or a subtype
    /// of it, is left as it is. `.unclassified` writes nothing, as hledger
    /// has no code for it, and comes back as no type at all. `type` is then
    /// the base of the first `type:` tag the comment writes, so a parsed
    /// directive reports the type its line declares, and a decoded one, whose
    /// comment carries the tag already, gains no second.
    ///
    /// The result is `comment` with a `type:` tag for `type` in front, unless
    /// its first `type:` tag already declares it. An empty comment becomes
    /// the tag alone, as a comma after it would leave the comment ending in
    /// a space the trimmed rule refuses.
    static func comment(_ comment: String?, declaring type: AccountType?) -> String? {
        guard let type, let code = DetailedAccountType(rawValue: type.rawValue.capitalized)?.code,
              declaredType(in: comment) != type else { return comment }
        guard let comment, !comment.isEmpty else { return "type: \(code)" }
        return "type: \(code), \(comment)"
    }

    /// The base type the first `type:` tag of `comment` declares, or `nil`
    /// when there is none or it names no type, which the parser refuses on
    /// its own terms before it gets here.
    static func declaredType(in comment: String?) -> AccountType? {
        guard let comment, let type = try? DetailedAccountType.declared(in: [comment], directive: "") else {
            return nil
        }
        return type.base
    }
}
