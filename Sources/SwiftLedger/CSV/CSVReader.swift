// MARK: - Reading CSV records

import Foundation

/// One record of CSV data: its fields, unquoted, and the 1-based line it
/// starts on, for locating an error in it.
struct CSVRecord {
    var fields: [String]
    var line: Int
}

/// Reads delimiter-separated values as hledger 2.0 reads them: RFC 4180,
/// with the separator the file's extension or its rules choose.
///
/// hledger accepts only valid CSV, so this refuses what it refuses rather
/// than guessing: a value may be enclosed in double quotes, with `""` for a
/// quote inside it and line breaks allowed, and nothing may stand between a
/// closing quote and the next separator; an unquoted value may hold no quote
/// at all. A blank line, or one of nothing but spaces and tabs, is no record.
/// A byte order mark in front of the data is no part of it.
enum CSVReader {
    /// The records of `text` separated by `separator`, after the first
    /// `skip` lines that are not blank, which are header lines and need not
    /// be valid CSV.
    ///
    /// - Throws: `LedgerError.parseError` at the line of the first invalid
    ///   value, with hledger's reason in words.
    static func records(in text: String, separator: Character, skip: Int) throws -> [CSVRecord] {
        var scalars = Substring(text).unicodeScalars
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        var reader = Cursor(scalars: Array(scalars), separator: separator.unicodeScalars.first ?? ",")
        reader.skipLines(skip)
        var records: [CSVRecord] = []
        while let record = try reader.nextRecord() {
            records.append(record)
        }
        return records
    }

    /// Where the reading stands in the data, scalar by scalar: `"\r\n"` is a
    /// single `Character`, and a line ending has to be seen as one.
    private struct Cursor {
        let scalars: [Unicode.Scalar]
        let separator: Unicode.Scalar
        var index = 0
        var line = 1

        var atLineEnd: Bool {
            index >= scalars.count || scalars[index] == "\n" || scalars[index] == "\r"
        }

        /// Steps over the line ending at `index`, `\r\n` counted as one.
        mutating func skipLineEnd() {
            guard index < scalars.count else { return }
            if scalars[index] == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { index += 1 }
            index += 1
            line += 1
        }

        /// Passes over `count` lines that are not blank, and every blank one
        /// among them.
        mutating func skipLines(_ count: Int) {
            var skipped = 0
            while skipped < count, index < scalars.count {
                if !isBlankLine { skipped += 1 }
                while !atLineEnd {
                    index += 1
                }
                skipLineEnd()
            }
        }

        /// Whether the line starting at `index` holds nothing but spaces and
        /// tabs.
        var isBlankLine: Bool {
            var probe = index
            while probe < scalars.count, scalars[probe] == " " || scalars[probe] == "\t" {
                probe += 1
            }
            return probe >= scalars.count || scalars[probe] == "\n" || scalars[probe] == "\r"
        }

        mutating func nextRecord() throws -> CSVRecord? {
            while index < scalars.count, isBlankLine {
                while !atLineEnd {
                    index += 1
                }
                skipLineEnd()
            }
            guard index < scalars.count else { return nil }
            let start = line
            var fields: [String] = []
            while true {
                try fields.append(nextField())
                guard index < scalars.count, scalars[index] == separator else { break }
                index += 1
            }
            skipLineEnd()
            return CSVRecord(fields: fields, line: start)
        }

        private mutating func nextField() throws -> String {
            guard index < scalars.count, scalars[index] == "\"" else { return try unquotedField() }
            index += 1
            var value = String.UnicodeScalarView()
            while true {
                guard index < scalars.count else {
                    throw LedgerError.parseError(line: line, message: "A quoted CSV value is never closed")
                }
                let scalar = scalars[index]
                index += 1
                if scalar == "\"" {
                    guard index < scalars.count, scalars[index] == "\"" else { break }
                    index += 1
                } else if scalar == "\n" || scalar == "\r" && scalars[safe: index] != "\n" {
                    line += 1
                }
                value.append(scalar)
            }
            guard atLineEnd || scalars[index] == separator else {
                throw LedgerError.parseError(
                    line: line, message: "A quoted CSV value is followed by '\(scalars[index])' before the separator",
                )
            }
            return String(value)
        }

        private mutating func unquotedField() throws -> String {
            var value = String.UnicodeScalarView()
            while !atLineEnd, scalars[index] != separator {
                guard scalars[index] != "\"" else {
                    throw LedgerError.parseError(
                        line: line, message: "An unquoted CSV value holds a '\"', which only a quoted one may",
                    )
                }
                value.append(scalars[index])
                index += 1
            }
            return String(value)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
