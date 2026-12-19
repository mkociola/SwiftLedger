// MARK: - Reading CSV data an `include` line names

import Foundation

extension JournalParser {
    /// How a file an `include` line matched is read.
    enum IncludeFormat: Equatable {
        case journal
        /// CSV data, with the separator its extension or prefix implies,
        /// read by the rules file named like it with `.rules` added.
        case csv(Character)
        /// A rules file, read for the data its `source` rule names.
        case rules
    }

    /// The entries the CSV data at `url`, or the data the rules file at
    /// `url` names, generates, as the journal of their own an `include`
    /// line holds them in.
    ///
    /// Every file is read through `context.read`: the rules, the files they
    /// include and the data. A rules file's `source` is looked for as
    /// hledger 2.0 looks for it (`CSVRules.dataFile(mainJournal:)`), and when
    /// it matches no file the data is empty. Nothing is ever run, moved or
    /// written.
    ///
    /// - Throws: `LedgerError.unreadableInclude` for a rules or data file
    ///   that cannot be read, or a rules file with no `source` rule to read
    ///   by itself; `LedgerError.inIncludedFile`, naming the rules or the
    ///   data file, for an error in either.
    func csvFile(
        _ url: URL, format: IncludeFormat, argument: String, style: JournalStyleCollector, context: ParseContext,
    ) throws -> ParsedFile {
        let read = context.read ?? { try Data(contentsOf: $0) }
        let rulesFile = format == .rules ? url : URL(fileURLWithPath: url.path + ".rules")
        let rules = try CSVRules.read(rulesFile, reading: read)
        var data: URL? = url
        if format == .rules {
            guard rules.source != nil else {
                let reason = "it has no source rule naming the data to read"
                throw LedgerError.unreadableInclude(argument, reason: reason)
            }
            data = rules.dataFile(mainJournal: context.chain.first ?? url)
        }
        var parsed = ParsedFile(
            items: [], style: JournalStyleCollector(), lineEnding: .unix, file: data, rulesFile: rulesFile,
        )
        guard let data else { return parsed }
        let bytes: Data
        do { bytes = try read(data) } catch {
            throw LedgerError.unreadableInclude(argument, reason: error.localizedDescription)
        }
        guard let text = String(data: bytes, encoding: rules.encoding ?? .utf8) else {
            let reason = "\(data.lastPathComponent) is not in the encoding its rules name"
            throw LedgerError.unreadableInclude(argument, reason: reason)
        }
        let separator: Character =
            switch format {
            case let .csv(separator): separator
            default: ["ssv": ";", "tsv": "\t"][data.pathExtension.lowercased()] ?? ","
            }
        do {
            let records = try CSVReader.records(
                in: text, separator: rules.separator ?? separator, skip: rules.skip ?? 0,
            )
            let conversion = CSVConversion(rules: rules, parser: self, aliases: style.accountNames)
            // A commodity alias converts an amount from CSV data as it does
            // one a journal writes, as hledger 2.0 converts it.
            let aliases = style.commodityAliases
            parsed.items = try conversion.entries(of: records).map { entry in
                var converted = entry
                converted.rawPostings = entry.rawPostings.map(aliases.converted)
                return try item(converted)
            }
        } catch let error as LedgerError {
            throw LedgerError.inIncludedFile(data.path, underlying: error)
        }
        return parsed
    }

    /// A generated entry as a finished transaction, or as an entry
    /// `finish(_:)` completes once every file is read when it holds a
    /// balance assignment.
    private func item(_ entry: RawEntry) throws -> ParsedItem {
        guard !entry.rawPostings.contains(where: Self.isAssignment) else { return .entry(entry) }
        return try located(line: entry.lineNumber, entry: entry.headerLine) {
            try .item(.transaction(transaction(of: entry)))
        }
    }
}

extension Transaction {
    /// This entry with its postings dated as hledger dates a CSV posting's
    /// comment: by a `date:` tag or a bracketed date that writes its year,
    /// never by a secondary date.
    var datedAsCSVData: Transaction {
        var copy = self
        copy.postings = postings.map { posting in
            var dated = posting
            dated.date2 = nil
            var undated = dated
            undated.date = nil
            // A date that moves with the year it is read in left its year
            // out, and hledger passes over one in CSV data.
            if (try? undated.datedByComments(year: date.year + 1))?.date != posting.date { dated.date = nil }
            return dated
        }
        return copy
    }
}
