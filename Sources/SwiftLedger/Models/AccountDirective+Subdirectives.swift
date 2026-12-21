// MARK: - The lines indented under an account line

import Foundation

public extension AccountDirective {
    /// This declaration for the account `name`: the same comment, and so the
    /// same type, and the same lines indented under it, written from its
    /// fields rather than from the line it was read from.
    ///
    /// - Throws: What `init(name:type:comment:)` throws for `name`.
    func renamed(to name: String) throws -> AccountDirective {
        var renamed = try AccountDirective(name: name, comment: comment)
        renamed.subdirectives = subdirectives
        return renamed
    }
}

extension Journal {
    /// The indented lines directly below the item at `index`, which an
    /// `account` directive there owns. A blank line ends them, as it does for
    /// the parser; a line of nothing but spaces does not.
    func subdirectiveRange(below index: Int) -> Range<Int> {
        var end = index + 1
        while end < items.count, let text = items[end].verbatimLine, text.isIndentedLine {
            end += 1
        }
        return index + 1 ..< end
    }

    /// `directive`, read from `index`, carrying the lines indented under it.
    func withSubdirectives(_ directive: AccountDirective, at index: Int) -> AccountDirective {
        var block = directive
        block.subdirectives = Array(items[subdirectiveRange(below: index)])
        return block
    }
}
