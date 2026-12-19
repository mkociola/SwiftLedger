// MARK: - Following `include` lines

import Foundation

extension JournalParser {
    /// What a parse needs beyond the text: the file the text came from, with
    /// a way to read the files it includes and the files that included it,
    /// and the declarations in force where an `include` line reads it.
    ///
    /// Text with no file reads with none of it, which is how `parse(_:)`
    /// keeps an `include` line as a directive.
    struct ParseContext {
        var file: URL?
        /// Reads a file's bytes: a journal is decoded as UTF-8, and CSV data
        /// in the encoding its rules name.
        var read: ((URL) throws -> Data)?
        /// The file being read and every file whose `include` line led to it,
        /// to refuse a file that includes one of its own includers.
        var chain: [URL] = []
        var style = JournalStyleCollector()
        var year = YearScope()
        /// Whether the parse only looks for commodity aliases, and reads no
        /// entry beyond its extent (`withCommodityAliases(_:)`).
        var findingAliases = false
        /// Whether that parse also reads each entry's amounts for the places
        /// they show, still building no transaction, for a journal whose
        /// entries balance only once their aliases are converted.
        var observingAmounts = false
    }

    /// The journal `read` parses from `context`, with the declarations its
    /// whole file tree makes that an entry above them is read by: the
    /// commodity aliases, which convert the amounts above their `commodity`
    /// line too (`CommodityAliases`), and what decides how an entry holding
    /// a lot balances (`LotContext`).
    ///
    /// Most journals need neither, and are read once. One that does is read
    /// again with them, since an entry may balance only once its amounts are
    /// converted or its gain is left out. One that is refused is first read
    /// for the declarations alone, passing over every entry, and so is one
    /// with commodity aliases, since that reading tells the places a
    /// `commodity` or `D` line declares from the places the amounts show.
    /// One with aliases refused the first time is read once more, for the
    /// places its amounts show, before the reading with the aliases.
    func withCommodityAliases(_ context: ParseContext, _ read: (ParseContext) throws -> ParsedFile) throws -> Journal {
        let plain = Result { try finish(read(context)) }
        var full = context
        var scan = context
        scan.findingAliases = true
        let declarations: Journal = if case let .success(journal) = plain {
            journal
        } else {
            try finish(read(scan))
        }
        full.style.commodityAliases = try CommodityAliases(journal: declarations)
        full.style.lots = LotContext(journal: declarations)
        let lots = full.style.lots
        let needsLots = lots.declaresAnything && ((try? plain.get()).map(lots.mayHoldLots) ?? true)
        guard !full.style.commodityAliases.isEmpty || needsLots else { return try plain.get() }
        if !full.style.commodityAliases.isEmpty {
            let declared = (try? plain.get()) == nil ? declarations : try finish(read(scan))
            // A refused plain reading shows no places, and the scan reads
            // only the directives, so the places the amounts show come from a
            // reading of the amounts alone, where hledger takes them as well.
            var observing = scan
            observing.observingAmounts = true
            let observed = try (try? plain.get()) ?? finish(read(observing))
            full.style.commodityAliases.learnPlaces(
                declared: declared.commodityFormats, observed: observed.commodityFormats,
            )
        }
        return try finish(read(full))
    }

    /// How many lines the entry whose header is at `index` spans, for a
    /// parse that only finds aliases to pass over: the header and the
    /// indented lines under it, up to a blank line or one of nothing but
    /// spaces. A parse that also observes amounts reads the entry's postings
    /// first, for the places they show. An entry refused there is refused
    /// again by the reading with the aliases, which has the error to show.
    func skim(
        _ index: Int, _ lines: [String], _ year: YearScope, _ style: inout JournalStyleCollector,
        _ context: ParseContext,
    ) -> Int {
        if context.observingAmounts {
            _ = try? parseTransaction(lines: lines, from: index, year: year.current, into: &style)
        }
        return 1 + lines[(index + 1)...].prefix { $0.isIndentedLine && !$0.allSatisfy(\.isWhitespace) }.count
    }

    /// The reader formats hledger reads through `include` that SwiftLedger
    /// does not, by extension or by a `FORMAT:` prefix.
    private static let unreadFormats: Set<String> = ["timeclock", "timedot"]

    /// Parses the file at `url`, following its `include` lines as hledger
    /// does, and returns its `Journal`.
    ///
    /// An included file's journal sits in the `.include` item of the line
    /// that read it, so each file keeps its own layout and its own `file`,
    /// and an edit is written back to the file it came from. A relative path
    /// is read from the directory of the file holding the line, `~` is the
    /// home directory, and a glob (`*`, `?`, `[...]`, `**`) reads every match
    /// in sorted order, passing over the including file itself. The included
    /// file reads under the `alias`, `apply account`, `Y`, `D`, `commodity`
    /// and `decimal-mark` lines in force at the line, and what it declares
    /// stays in it, but for its `commodity` lines, which hledger keeps in
    /// force below the line.
    ///
    /// A `.csv`, `.ssv` or `.tsv` file, or one a `csv:`, `ssv:` or `tsv:`
    /// prefix names, is CSV data read by the rules file beside it, and a
    /// `.rules` file is read for the data its `source` rule names, as hledger
    /// reads them (`csvFile(_:format:argument:style:context:)`). The entries
    /// they generate sit in a journal of their own whose `csvRules` is set:
    /// they stand at the `include` line like any included file's, and no file
    /// holds them as text, so nothing can edit or write them.
    ///
    /// - Throws: `LedgerError.unreadableInclude` for a line matching no file
    ///   or a file that cannot be read, since loading without it would show
    ///   balances missing every entry in it; `LedgerError.parseError` for an
    ///   `include` with no path, one that forms a cycle, or one hledger would
    ///   read as timeclock or timedot, which SwiftLedger does not read;
    ///   `LedgerError.inIncludedFile`, located at the `include` line, for an
    ///   error inside an included file. The top file's own read error is
    ///   thrown as it came.
    public func parse(fileAt url: URL) throws -> Journal {
        try parse(fileAt: url) { try Data(contentsOf: $0) }
    }

    /// `parse(fileAt:)` with every file, the top one included, read by
    /// `read`, so the store can record what it read and the manager can
    /// serve the text it is about to save.
    func parse(fileAt url: URL, reading read: @escaping (URL) throws -> Data) throws -> Journal {
        let file = url.standardizedFileURL
        let text = try Self.utf8Text(read(file), of: file)
        return try withCommodityAliases(ParseContext(file: file, read: read, chain: [file])) {
            try parse(text, in: $0)
        }
    }

    /// `data` as UTF-8 text, or the error `String(contentsOf:encoding:)`
    /// throws for a file in another encoding.
    static func utf8Text(_ data: Data, of file: URL) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSFilePathErrorKey: file.path])
        }
        return text
    }

    /// The item for a line the earlier branches of `parse` left alone: the
    /// line read for what it declares and kept as a `.directive`, or, in a
    /// file, an `include` line with the journals of the files it names.
    func unmodelledItem(
        at index: Int,
        in lines: [String],
        style: inout JournalStyleCollector,
        year: inout YearScope,
        context: ParseContext,
    ) throws -> ParsedItem {
        try declare(at: index, in: lines, into: &style, year: &year)
        let line = lines[index]
        guard let file = context.file, let read = context.read,
              let argument = try Self.includeArgument(line, lineNumber: index + 1)
        else { return .item(.directive(line)) }
        let (path, prefix) = Self.includePath(argument)
        let matches = Self.includeMatches(path, from: file.deletingLastPathComponent())
        guard !matches.isEmpty else { throw LedgerError.unreadableInclude(argument, reason: "No files were matched") }
        // A glob matching the file it is written in, `*.journal` in a
        // `.journal` file, passes over it, as hledger does.
        let files = try matches.filter { $0.path != file.path }.map { url in
            guard !context.chain.contains(where: { $0.path == url.path }) else {
                throw LedgerError.parseError(line: index + 1, message: "This included file forms a cycle: \(url.path)")
            }
            let format = try Self.includeFormat(of: url, prefix: prefix, lineNumber: index + 1)
            guard format == .journal else {
                return try csvFile(url, format: format, argument: argument, style: style, context: context)
            }
            let text: String
            do { text = try Self.utf8Text(read(url), of: url) } catch {
                throw LedgerError.unreadableInclude(argument, reason: error.localizedDescription)
            }
            let child = ParseContext(
                file: url, read: read, chain: context.chain + [url], style: style.declarations, year: year,
                findingAliases: context.findingAliases, observingAmounts: context.observingAmounts,
            )
            do {
                let parsed = try parse(text, in: child)
                // hledger keeps an included file's `commodity` lines in force
                // after the `include` line, in this file and in the files it
                // includes next, where every other declaration stays behind.
                style.adoptCommodityDeclarations(of: parsed.style)
                return parsed
            } catch let error as LedgerError {
                throw LedgerError.inIncludedFile(url.path, underlying: error)
            }
        }
        return .include(line: line, lineNumber: index + 1, files: files)
    }

    /// The path an `include` line at the margin names, as written, or `nil`
    /// for any other line. A `;` ends it, however few spaces come before it,
    /// as do the spaces after it; a `#` does not, as hledger reads it.
    private static func includeArgument(_ line: String, lineNumber: Int) throws -> String? {
        let body = directive(line)[...]
        guard body.hasPrefix("include") else { return nil }
        let rest = body.dropFirst("include".count)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        let argument = rest.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
        guard !argument.isEmpty else {
            let message = "include needs a file path or glob pattern argument"
            throw LedgerError.parseError(line: lineNumber, message: message)
        }
        return argument
    }

    /// The path to look for, with its `FORMAT:` prefix taken off and `~`
    /// expanded, and the prefix, which outranks the extension of each file
    /// the path matches. A prefix hledger does not know is part of the name,
    /// as `rules:x.csv` and `ledger:x` are to hledger 2.0.
    private static func includePath(_ argument: String) -> (String, String?) {
        var path = argument
        let prefix = String(path.prefix { $0 != ":" })
        let formats = unreadFormats.union(["journal", "csv", "ssv", "tsv"])
        let isPrefixed = prefix.count < path.count && formats.contains(prefix)
        if isPrefixed { path.removeFirst(prefix.count + 1) }
        if path == "~" || path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst() }
        return (path, isPrefixed ? prefix : nil)
    }

    /// How a file an `include` line matched is read: by the line's prefix
    /// when it wrote one, and by the file's extension otherwise, as hledger
    /// picks its reader. Anything that is not CSV data or a rules file is a
    /// journal.
    private static func includeFormat(of url: URL, prefix: String?, lineNumber: Int) throws -> IncludeFormat {
        let format = prefix ?? url.pathExtension.lowercased()
        if unreadFormats.contains(format) {
            throw LedgerError.parseError(
                line: lineNumber,
                message: "SwiftLedger does not read timeclock or timedot files, and hledger reads \(url.path) as one",
            )
        }
        return switch format {
        case "csv": .csv(",")
        case "ssv": .csv(";")
        case "tsv": .csv("\t")
        case "rules": .rules
        default: .journal
        }
    }

    /// The regular files `path` names, read from `directory` when it is
    /// relative, sorted by path, with no file twice.
    ///
    /// A component holding `*`, `?` or `[` is matched against the names in
    /// each directory reached so far with `fnmatch`, `FNM_PERIOD` keeping
    /// `*` off dotfiles as a shell does, and `**` stands for that directory
    /// and every one below it. A directory is never a match, and nor is
    /// anything a path ending in `/` names, which names a directory.
    static func includeMatches(_ path: String, from directory: URL) -> [URL] {
        guard !path.hasSuffix("/") else { return [] }
        var candidates = [path.hasPrefix("/") ? URL(fileURLWithPath: "/") : directory]
        let manager = FileManager.default
        for component in path.split(separator: "/").map(String.init) {
            if component == "**" {
                candidates = candidates.flatMap { [$0] + subdirectories(of: $0) }
            } else if component.contains(where: { "*?[".contains($0) }) {
                candidates = candidates.flatMap { parent in
                    let names = (try? manager.contentsOfDirectory(atPath: parent.path)) ?? []
                    return names.filter { fnmatch(component, $0, FNM_PERIOD) == 0 }.map { parent.appending(path: $0) }
                }
            } else {
                candidates = candidates.map { $0.appending(path: component) }
            }
        }
        let files = candidates.map(\.standardizedFileURL).filter { url in
            var isDirectory: ObjCBool = false
            return manager.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
        var seen = Set<String>()
        return files.filter { seen.insert($0.path).inserted }.sorted { $0.path < $1.path }
    }

    /// Every directory below `directory`, hidden ones left out as `**` leaves
    /// them out in a shell.
    private static func subdirectories(of directory: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles],
        )
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }
}

extension Journal {
    /// A journal of one file, with the layout `style` watched it written in.
    init(items: [JournalItem], style: JournalStyleCollector, lineEnding: LineEnding, file: URL?) {
        self.init(
            items: items,
            commodityFormats: style.formats,
            amountAlignment: style.amountAlignment,
            postingIndent: style.postingIndent,
            lineEnding: lineEnding,
            file: file,
        )
    }
}
