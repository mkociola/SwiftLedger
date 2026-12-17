// MARK: - Finding the data a rules file names

import Foundation

extension CSVRules {
    /// The data file the `source` rule names, found where hledger 2.0 looks
    /// for it, or `nil` when it names none that exists, which hledger reads
    /// as no data.
    ///
    /// An absolute path, or one starting with `~`, is used as written. A
    /// path starting with `./` or `../` is read from the rules file's
    /// directory. Any other path is looked for in the `data/` directory next
    /// to the main journal, then in `~/Downloads`. A glob matching several
    /// files reads the newest of them.
    func dataFile(mainJournal: URL) -> URL? {
        guard let pattern = source?.pattern else { return nil }
        let path = Self.expandingHome(pattern)
        let directories: [URL] =
            if path.hasPrefix("/") || path.hasPrefix("./") || path.hasPrefix("../") {
                [file.deletingLastPathComponent()]
            } else {
                [
                    mainJournal.deletingLastPathComponent().appending(path: "data", directoryHint: .isDirectory),
                    URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Downloads", directoryHint: .isDirectory),
                ]
            }
        for directory in directories {
            let matches = JournalParser.includeMatches(path, from: directory)
            if let newest = matches.max(by: { Self.modified($0) < Self.modified($1) }) { return newest }
        }
        return nil
    }

    private static func modified(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
