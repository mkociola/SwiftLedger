extension JournalSerializer {
    /// Try the original lines in the entry that will actually be written.
    /// An expression can change value even when its own line has not moved.
    /// For instance, adding a dollar amount in cents makes `$100 / 3` read
    /// as $33.33 where it used to read as $33.
    func restoringExpressions(_ expressions: [Int: Posting], in lines: [String], walk: FileWalk) -> [String] {
        guard !expressions.isEmpty else { return lines }
        var proposed = lines
        for (index, posting) in expressions {
            // A decoded posting must never supply an extra journal line.
            guard let line = posting.expressionLine, !line.utf8.contains(10), !line.utf8.contains(13) else { continue }
            proposed[index] = line
        }

        // Replacing a stale expression by its value can itself change the
        // places another rounds to. Check the remaining lines once more,
        // falling back to the formatted entry if they no longer agree.
        let parser = JournalParser()
        for _ in 0 ..< 2 {
            var style = walk.declared
            style.lots = walk.lots
            guard let (entry, count) = try? parser.rawTransaction(
                lines: proposed, from: 0, year: walk.year.current, into: &style,
            ), count == proposed.count else { return lines }
            let postings = Dictionary(uniqueKeysWithValues: entry.rawPostings.map { ($0.lineNumber - 1, $0) })
            var changed = false
            for (index, held) in expressions where proposed[index] != lines[index] {
                if let raw = postings[index], let amount = raw.amount {
                    let read = JournalParser.posting(from: raw, amount: amount)
                    if (try? read.datedByComments(year: entry.header.date.year)) == held { continue }
                }
                proposed[index] = lines[index]
                changed = true
            }
            if !changed {
                // An assignment needs the rest of the journal to resolve.
                if entry.rawPostings.contains(where: JournalParser.isAssignment) { return proposed }
                return (try? parser.transaction(of: entry)) == nil ? lines : proposed
            }
        }
        return lines
    }
}
