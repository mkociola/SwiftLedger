// MARK: - The line a directive was read from

import Foundation

public extension AccountDirective {
    /// The encoded shape of a directive. `sourceText` is deliberately absent,
    /// as it is from a transaction's: it describes one file's layout, and a
    /// decoded directive is written from its fields.
    internal enum CodingKeys: String, CodingKey {
        case name, type, comment, writtenName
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
