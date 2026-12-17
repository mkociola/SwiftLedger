// MARK: - Reading a written number

import Foundation

extension JournalParser {
    /// A number as the file wrote it: the unsigned value, and its shape.
    struct ScannedNumber {
        var magnitude: Decimal
        var shape: NumberShape
    }

    /// How the directives above an amount have declared its decimal mark:
    /// the mark, and whether a `decimal-mark` line declared it, which holds
    /// every number below it to the mark (see `scanNumber`).
    struct DeclaredMark {
        var mark: Character
        var isStrict: Bool
    }

    /// Whether `character` can open the number part of an amount: an ASCII
    /// digit, or the point. See `Character.isASCIIDigit` for why the digits
    /// are counted the narrow way.
    ///
    /// Not the comma, which hledger reads as a symbol character wherever a
    /// symbol can stand: `€,500` is five hundred of `€,` and `,5` five of
    /// `,`, in that tool and in this one (issue #82). A comma opens a number
    /// only where no symbol can, after a space or a sign: `€ ,500` and
    /// `€-,5` divide.
    static func opensNumber(_ character: Character) -> Bool {
        character.isASCIIDigit || character == "."
    }

    /// Whether `character` is a digit group mark that never divides the
    /// fraction: an underscore, an apostrophe or a space, as hledger 2.0
    /// reads `1_000_000.00`, `CHF 1'000'000.00` and `1 000 000.00`. Each is a
    /// mark only between two digits, so `E'10` is ten of `E'` and `10 E_R`
    /// ten of `E_R`, as there.
    static func onlyGroups(_ character: Character) -> Bool {
        character == "_" || character == "'" || character == " "
    }

    /// Where the number `text` opens with stops: past every digit and both
    /// dividing marks, and past a mark that only groups when a digit stands
    /// on each side of it. `1 000 EUR` stops before ` EUR`, `1  000` after
    /// the `1`, which leaves the rest for the caller to refuse.
    static func endOfNumber(in text: String) -> String.Index {
        let characters = Array(text)
        var offset = 0
        while offset < characters.count {
            let character = characters[offset]
            let continues = character.isASCIIDigit || character == "." || character == ","
                || onlyGroups(character) && offset > 0 && characters[offset - 1].isASCIIDigit
                && offset + 1 < characters.count && characters[offset + 1].isASCIIDigit
            guard continues else { break }
            offset += 1
        }
        return text.index(text.startIndex, offsetBy: offset)
    }

    /// Reads a written number: ASCII digits, at most one decimal mark, and
    /// group marks sitting between digits. Both dividing marks are written
    /// `.` or `,` depending on where the file comes from, so which is which
    /// is read out of the number rather than assumed. `_`, `'` and a space
    /// group and never divide (`onlyGroups`).
    ///
    /// The rules are hledger's:
    ///
    /// - two different marks: the last one divides the fraction and the other
    ///   groups, so `1,000.00`, `1.000,00` and `1 000,00` are all one
    ///   thousand and `12.345,678` is twelve thousand odd; a last mark that
    ///   only groups is no number, `1,000 000` or `1.000_1`, and nor are
    ///   two marks that both only group, `1_000'000`;
    /// - one mark written more than once: all of them group and there is no
    ///   fraction, so `1.000.000` is a million and `1,00,000` is a hundred
    ///   thousand;
    /// - one mark, and a directive above the number: `declared` is what the
    ///   file's `commodity`, `D` or `decimal-mark` directives say the decimal
    ///   mark is (`JournalStyleCollector.declaredDecimalMark(for:)`). The
    ///   mark divides when it is that one and groups otherwise, whatever
    ///   follows it, so `€1.000` under `commodity €1.000,00` is a thousand
    ///   and `€12.50` under `decimal-mark ,` is twelve hundred and fifty. A
    ///   mark with nothing on one side of it divides either way, since there
    ///   is nothing there to group;
    /// - one mark and no directive: it divides, whatever follows it, so
    ///   `12,50` is 12.5, `1,000` and `1.000` are both one, `0,500` is half a
    ///   unit and `5,` is 5. A mark with exactly three digits after it used
    ///   to get ledger-cli's tie-break instead, `,` grouping and `.`
    ///   dividing, so `1,000` was a thousand (issue #83); a file written for
    ///   ledger-cli says so with a `commodity` or `decimal-mark` line.
    ///
    /// A `decimal-mark` line goes further than a `commodity` or `D` line, as
    /// it does in hledger 2.0: below it, a number whose decimal mark is the
    /// other one, by any of the rules above, is refused rather than read
    /// (`€1,000.5`, `€.500` and `€5.` under `decimal-mark ,`), and so is one
    /// that writes the declared mark twice (`€1,000,000`). Read the lenient
    /// way, each was a number a thousandfold from the one hledger stops at.
    /// `isStrict` is false for a directive's own sample, which hledger reads
    /// by the declared mark without refusing it on either count.
    ///
    /// Group widths are not policed beyond being non-empty, which is hledger's
    /// reading: Indian grouping (`1,00,000`) is a hundred thousand there and
    /// here, while ledger-cli insists on groups of three and refuses it.
    /// `raw` is the amount as the file wrote it, which is what a refusal
    /// names.
    static func scanNumber(_ text: String, declared: DeclaredMark?, raw: String) throws -> ScannedNumber {
        let characters = Array(text)
        guard !characters.isEmpty,
              characters.allSatisfy({ $0.isASCIIDigit || $0 == "." || $0 == "," || onlyGroups($0) }),
              characters.contains(where: \.isASCIIDigit) else { throw LedgerError.invalidAmount(raw) }

        let marks = characters.indices.filter { !characters[$0].isASCIIDigit }
        let decimal = decimalMark(in: characters, marks: marks, declaredMark: declared?.mark)
        if let decimal, onlyGroups(characters[decimal]) { throw LedgerError.invalidAmount(raw) }
        if let declared, declared.isStrict {
            try holdToDeclaredMark(declared.mark, characters: characters, marks: marks, decimal: decimal, raw: raw)
        }
        let groups = marks.filter { $0 != decimal }
        guard groupsAreWellPlaced(groups, in: characters),
              let number = number(from: characters, decimal: decimal, groups: groups)
        else { throw LedgerError.invalidAmount(raw) }
        return number
    }

    /// Refuses a number below a `decimal-mark` line that writes the declared
    /// mark more than once, or divides by the other one, worded as hledger
    /// words the two.
    private static func holdToDeclaredMark(
        _ mark: Character, characters: [Character], marks: [Int], decimal: Int?, raw: String,
    ) throws {
        if marks.count(where: { characters[$0] == mark }) > 1 {
            throw LedgerError.unreadableAmount(raw, reason: "the decimal mark is declared to be '\(mark)', "
                + "so it can appear only once")
        }
        if let decimal, characters[decimal] != mark {
            throw LedgerError.unreadableAmount(raw, reason: "the decimal mark is declared to be '\(mark)', "
                + "but this number's decimal mark is '\(characters[decimal])'")
        }
    }

    /// Which mark divides the fraction, as an index into the number, or `nil`
    /// when every mark groups and the number has no fraction at all. The
    /// caller refuses an answer that only groups.
    private static func decimalMark(in characters: [Character], marks: [Int], declaredMark: Character?) -> Int? {
        guard let last = marks.last else { return nil }
        if Set(marks.map { characters[$0] }).count > 1 { return last }
        if marks.count > 1 || onlyGroups(characters[last]) { return nil }
        // A lone mark divides, as hledger reads it, unless a directive says
        // otherwise: the declared mark divides, and any other mark groups
        // whatever follows it, so `€12.50` under `commodity €1.000,00` is
        // twelve hundred and fifty. A mark with nothing on one side of it
        // divides under either directive, since there is nothing there to
        // group: `€.500` under `commodity €1.000,00` is half a euro and `€5.`
        // is five, here and in hledger. Under `decimal-mark ,` the caller
        // then refuses both, as hledger 2.0 does.
        guard let declaredMark else { return last }
        let divides = last == 0 || last == characters.count - 1 || characters[last] == declaredMark
        return divides ? last : nil
    }

    /// Whether every group mark is the same character, written between two
    /// digits.
    ///
    /// `,000`, `1,,000`, `1,000,` and `1,.5` fail on the digits, and
    /// `1.000,000.00` fails on the character: its last mark divides, which
    /// leaves a `.` and a `,` both claiming to group, and a number cannot
    /// group two ways at once.
    private static func groupsAreWellPlaced(_ groups: [Int], in characters: [Character]) -> Bool {
        guard let mark = groups.first.map({ characters[$0] }) else { return true }
        return groups.allSatisfy { index in
            characters[index] == mark
                && index > 0 && characters[index - 1].isASCIIDigit
                && index < characters.count - 1 && characters[index + 1].isASCIIDigit
        }
    }

    /// The value and the shape, once the marks have been told apart. The
    /// fraction needs no filtering: the decimal mark is the last mark there
    /// is, so nothing but digits follows it.
    ///
    /// The marks go into the shape as the characters the number actually
    /// wrote, read the way they were read.
    private static func number(from characters: [Character], decimal: Int?, groups: [Int]) -> ScannedNumber? {
        let integerDigits = characters[..<(decimal ?? characters.count)].filter(\.isASCIIDigit)
        let fractionDigits = decimal.map { Array(characters[($0 + 1)...]) } ?? []
        var text = integerDigits.isEmpty ? "0" : String(integerDigits)
        if !fractionDigits.isEmpty { text += "." + String(fractionDigits) }

        guard let magnitude = Decimal(string: text) else { return nil }
        return ScannedNumber(
            magnitude: magnitude,
            shape: NumberShape(
                fractionDigits: fractionDigits.count,
                usesSeparator: !groups.isEmpty,
                canShowGrouping: integerDigits.count > 3,
                decimalMark: decimal.map { characters[$0] },
                groupMark: groups.first.map { characters[$0] },
            ),
        )
    }
}
