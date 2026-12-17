// MARK: - What the lines written so far declare

import Foundation

extension JournalSerializer {
    /// Where the walk over one file stands: the lines written so far, and
    /// the directives in force at that point, read as `JournalParser` reads
    /// them. `Journal.commodityFormats` carries one mark per commodity for
    /// the whole file, and a `decimal-mark`, `commodity` or `D` line speaks
    /// from where it stands to the next one, so a rebuilt entry is written
    /// by the line above it rather than by the file as a whole (issue #80).
    /// They are read through the parser's own `declare(at:in:into:year:)`,
    /// over the lines written so far, so that an indented `format` line
    /// declares a style only where the next parse reads one, under a
    /// `commodity` block. Read wherever it stood, one under an `account`
    /// block gave its commodity a mark the parser does not read it by, and a
    /// rebuilt `4.50 EUR` came back as 450 EUR.
    struct FileWalk {
        var lines: [String] = []
        var declared = JournalStyleCollector()
        var year = JournalParser.YearScope()
        var inBlockComment = false
        /// What the whole journal declares about lots, for a rebuilt entry
        /// that disposes of one (`LotContext.writesElided(_:among:)`).
        var lots = LotContext()
    }

    /// Reads the aliases the `account` line just written declares, with
    /// `below` the items after it, into `walk`, as the parser reads them
    /// (`JournalParser.declareAccountAliases(of:below:into:)`), so that a
    /// rebuilt entry below it is spelled as the next parse books it.
    func declareAccountAliases(below: ArraySlice<JournalItem>, in walk: inout FileWalk) {
        guard let line = walk.lines.last else { return }
        let lines = below.lazy.map { $0.verbatimLine ?? "" }
        try? JournalParser().declareAccountAliases(of: line, below: lines, into: &walk.declared.accountNames)
    }
}
