// MARK: - A block comment left open at the end of the journal

import Foundation

extension Journal {
    /// The index of the line opening the block comment this journal ends
    /// inside, or `nil` when it ends outside one.
    ///
    /// Read forward, the way `JournalParser` reads the file and with its own
    /// keyword rule, because a block cannot be told from its last lines: an
    /// opening keyword inside a block is one more line of it, so the last
    /// such line in the journal is not always where its block began.
    ///
    /// The reading starts after the last item that is neither a directive nor
    /// a blank, rather than at the top. The parser reads no other kind inside
    /// a block and `append` puts none there, so in a journal those two made,
    /// whatever follows the last such item starts outside a block. Reading
    /// from the top instead costs a pass over every item on every append,
    /// which an importer adding entries in a loop pays once per entry.
    ///
    /// `remove` and `replace` can undo that, by taking a closing line out or
    /// putting an opening one in front of an entry, and so can a hand-built
    /// list of items. The entry left behind the opening line is then already
    /// text on the next load, and one appended afterwards follows it there.
    var openBlockCommentIndex: Int? {
        trailingBlocks.opening
    }

    /// Whether the journal's last line is a line of a block comment, its
    /// closing keyword included, rather than a blank one.
    ///
    /// hledger refuses a file whose last line is one of these with no newline
    /// after it, and so does `JournalParser` (issue #66). A parsed journal
    /// that ended in a newline ends on a blank item instead, but removing the
    /// entry that followed a closed block leaves the closing line last, so
    /// `JournalSerializer` asks this and writes the newline the file needs.
    var endsOnBlockCommentLine: Bool {
        trailingBlocks.endsOnBlockLine
    }

    /// Walks the directives and blanks at the end of the journal the way
    /// `JournalParser` reads them, for `openBlockCommentIndex` and
    /// `endsOnBlockCommentLine`.
    private var trailingBlocks: (opening: Int?, endsOnBlockLine: Bool) {
        // ponytail: starts after the last non-block item, which trusts that
        // none sits inside an open block. Scan from index 0, or have the
        // parser record the open block, if `remove`/`replace` on a block's
        // keyword lines has to be survived.
        let lastOutside = items.lastIndex {
            switch $0 {
            case .transaction, .accountDirective, .comment, .include: true
            case .directive, .blank: false
            }
        }
        let parser = JournalParser()
        var opening: Int?
        var inBlock = false
        for index in (lastOutside.map { $0 + 1 } ?? items.startIndex) ..< items.endIndex {
            guard case let .directive(text) = items[index] else { continue }
            inBlock = opening != nil || parser.isCommentBlockStart(text)
            if opening == nil {
                if parser.isCommentBlockStart(text) { opening = index }
            } else if parser.isCommentBlockEnd(text) {
                opening = nil
            }
        }
        guard case .directive = items.last else { return (opening, false) }
        return (opening, inBlock)
    }
}
