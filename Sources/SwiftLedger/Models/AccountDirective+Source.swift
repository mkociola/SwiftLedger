// MARK: - The line a directive was read from

import Foundation

public extension AccountDirective {
    /// The encoded shape of a directive. `sourceText` is deliberately absent,
    /// as it is from a transaction's: it describes one file's layout, and a
    /// decoded directive is written from its fields.
    internal enum CodingKeys: String, CodingKey {
        case name, type, comment, writtenName
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(type, forKey: .type)
        try container.encodeIfPresent(comment, forKey: .comment)
        try container.encodeIfPresent(writtenName, forKey: .writtenName)
    }

    /// Two directives are equal when they declare the same thing, whatever
    /// line either was read from. `Journal.remove(_:)` finds items by value,
    /// so comparing `sourceText` would make removing a directive depend on
    /// whether the caller held the parsed copy, as `Transaction ==` explains.
    static func == (lhs: AccountDirective, rhs: AccountDirective) -> Bool {
        lhs.name == rhs.name && lhs.type == rhs.type && lhs.comment == rhs.comment
            && lhs.writtenName == rhs.writtenName
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(type)
        hasher.combine(comment)
        hasher.combine(writtenName)
    }
}
