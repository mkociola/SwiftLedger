// MARK: - Reading the lot a posting's amount belongs to

import Foundation

extension JournalParser {
    /// What an amount field writes about the lot its amount belongs to, read
    /// but not yet tied to the amount: `cost` is as written, for the whole
    /// lot when `isTotal`.
    struct WrittenAnnotation {
        var date: JournalDate?
        var label: String?
        var cost: Amount?
        /// The decimal places the cost was written with.
        var places: Int?
        var isTotal = false
        var written: String

        /// The lot this annotation names on `amount`: a total cost divided
        /// among its units, as hledger divides it, unless there are none.
        func costBasis(of amount: Amount) -> CostBasis {
            let units = abs(amount.quantity)
            let unit = cost.map { total in
                guard isTotal, units != 0 else { return total }
                return Amount(
                    quantity: total.quantity / units, commodity: total.commodity,
                    commodityIsPrefix: total.commodityIsPrefix,
                )
            }
            var basis = CostBasis(date: date, label: label, cost: unit, isTotal: isTotal)
            basis.written = written
            basis.places = isTotal ? nil : places
            if isTotal, units != 0 { (basis.total, basis.units) = (cost, units) }
            return basis
        }
    }

    /// What one `{…}` holds, `DATE, "LABEL", COST`, each part optional.
    struct BasisParts {
        var date: JournalDate?
        var dateText: Substring?
        var label: String?
        var cost: Substring?
    }

    /// What a piece of an amount field beside the amount writes: a `{…}`
    /// lot, a Ledger `[DATE]` or `(LABEL)`, Ledger's virtual cost `(@)` or
    /// its valuation expression `((…))`.
    enum AnnotationPiece { case basis, date, note, virtualCost, valuation }

    /// Where the annotations of an amount field stand, and where its comment
    /// opens.
    struct AmountFieldScan {
        var pieces: [(kind: AnnotationPiece, range: Range<String.Index>)] = []
        var comment: String.Index?
        /// Why the field cannot be read: a label holding a `(`.
        var problem: String?
    }

    /// Takes the lot annotations out of a posting's amount field, as hledger
    /// 2.0 reads them, and returns the field without them, split by
    /// `splitAmountField`, and what they say.
    ///
    /// hledger writes the lot in braces, `{DATE, "LABEL", COST}`, each part
    /// optional and in that order, or `{{TOTAL}}`; Ledger writes the cost in
    /// braces and the date and the label apart, `{COST} [DATE] (LABEL)`, in
    /// any order. Either may stand before or after the `@` cost, and none
    /// after the `=` of a balance assertion. A `=` just inside the braces,
    /// Ledger's fixed price, is read past, as are Ledger's valuation
    /// expression `((…))` and its virtual cost `(@)`, which hledger reads as
    /// `@`. What hledger refuses is refused here with its reason
    /// (`LedgerError.unreadableAmount`): two pieces of one kind, hledger's
    /// braces with a date or a label beside Ledger's `[DATE]` or `(LABEL)`,
    /// parts out of order, a lot with no amount, and a cost or an assertion
    /// with none, `10 ABC {$5} (@)` or `10 ABC =`.
    ///
    /// `year` is the one a short `[DATE]` is read in, as a header's date is.
    func readAnnotation(
        _ field: String, year: Int?, lineNumber: Int, in style: inout JournalStyleCollector,
    ) throws -> (field: AmountField, annotation: WrittenAnnotation?) {
        let refuse = { (reason: String) in LedgerError.unreadableAmount(field, reason: reason) }
        let (rest, found) = try Self.unannotated(field)
        let split = splitAmountField(rest)
        // A cost also prices an amount, so hledger 2.0 refuses one with none
        // in front of it, `b  @ $1`, on every kind of posting.
        guard split.price?.isEmpty != true, split.assertion?.isEmpty != true,
              split.price == nil || !split.amount.isEmpty
        else {
            throw refuse("a cost or a balance assertion is written with no amount")
        }
        guard !found.isEmpty else { return (split, nil) }
        guard !split.amount.isEmpty else { throw refuse("a lot is written after an amount") }

        let pieces = found.values.sorted { $0.startIndex < $1.startIndex }
        var annotation = WrittenAnnotation(written: pieces.joined(separator: " "))
        if let braces = found[.basis] {
            annotation.isTotal = braces.hasPrefix("{{")
            var content = braces.dropFirst(annotation.isTotal ? 2 : 1).dropLast(annotation.isTotal ? 2 : 1)
                .drop { $0 == " " || $0 == "\t" }
            if content.first == "=" { content = content.dropFirst() }
            let parts = try Self.basisParts(content, in: field)
            guard parts.date == nil && parts.label == nil || found[.date] == nil && found[.note] == nil else {
                throw refuse("hledger lot syntax {...} cannot be combined with ledger-style [DATE] or (NOTE)")
            }
            (annotation.date, annotation.label) = (parts.date, parts.label)
            if let cost = parts.cost.map(String.init) {
                let parsed = try parseShapedAmount(cost, lineNumber: lineNumber, in: style)
                style.observe(cost, shape: parsed.shape, as: parsed.amount, posted: false)
                annotation.cost = parsed.amount
                annotation.places = parsed.shape.fractionDigits
            }
        }
        if let date = found[.date] {
            var text = date.dropFirst().dropLast().drop { $0 == " " }
            annotation.date = try Self.consumeDate(&text, year: year, lineNumber: lineNumber)
            guard text.allSatisfy({ $0 == " " }) else { throw refuse("[DATE] holds a date and nothing else") }
        }
        if let note = found[.note] {
            annotation.label = note.dropFirst().dropLast().filter { $0 != "\"" }
        }
        return (split, annotation)
    }

    /// `field` without its annotations, a virtual cost `(@)` turned into the
    /// `@` it stands for and a valuation expression `((…))` dropped, as
    /// hledger drops it, and each lot annotation it writes, by kind, refused
    /// when it writes two of one kind.
    ///
    /// An annotation ends the amount or cost it follows: only another
    /// annotation, a cost or a balance assertion may come after it. Taking
    /// it out must not join what stood on either side of it into one amount
    /// expression, `10 ABC {$50} * 2`, which hledger refuses.
    private static func unannotated(_ field: String) throws -> (rest: String, found: [AnnotationPiece: Substring]) {
        let scan = scanAmountField(field)
        if let problem = scan.problem { throw LedgerError.unreadableAmount(field, reason: problem) }
        var rest = ""
        var cursor = field.startIndex
        var found: [AnnotationPiece: Substring] = [:]
        var annotated = false
        let append = { (gap: Substring) throws in
            let ended = gap.prefix { $0 != "@" && $0 != "=" }
            guard !annotated || ended.allSatisfy({ $0 == " " || $0 == "\t" }) else {
                throw LedgerError.unreadableAmount(
                    field, reason: "only a cost or a balance assertion can follow a lot annotation",
                )
            }
            if ended.count < gap.count { annotated = false }
            rest += gap
        }
        for (kind, range) in scan.pieces {
            try append(field[cursor ..< range.lowerBound])
            cursor = range.upperBound
            annotated = kind != .virtualCost
            if kind == .virtualCost { rest += field[range].dropFirst().dropLast(); continue }
            rest += " "
            guard kind != .valuation else { continue }
            guard found[kind] == nil else {
                throw LedgerError.unreadableAmount(field, reason: "it writes two \(pieceName(kind))s")
            }
            found[kind] = field[range]
        }
        try append(field[cursor...])
        return (rest, found)
    }

    /// Reads what one `{…}` holds, `DATE, "LABEL", COST`, each part optional
    /// and in that order, a comma between two parts. The date is written
    /// year, month and day with `-` between them; the label in double
    /// quotes, which it cannot hold; and the cost is what is left, for the
    /// amount grammar to read. `field` names the amount field in the error.
    ///
    /// A lot subaccount's name may leave out the comma between the label and
    /// the cost, `{2026-01-15, "first" $50}`, which hledger 2.0 reads in a
    /// name and refuses after an amount: `isLotName` allows it.
    static func basisParts(_ content: Substring, in field: String, isLotName: Bool = false) throws -> BasisParts {
        let refuse = { (reason: String) in LedgerError.unreadableAmount(field, reason: reason) }
        var parts = BasisParts()
        var rest = content.drop { $0 == " " || $0 == "\t" }
        /// Past a part: the end, or a comma and another part.
        func separate() throws {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            guard !rest.isEmpty else { return }
            guard rest.first == "," else { throw refuse("expecting ',' or '}' after a part of a cost basis") }
            rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" }
            guard !rest.isEmpty else { throw refuse("a ',' in a cost basis is followed by another part") }
        }
        let token = rest.prefix { $0 != "," && $0 != " " && $0 != "\t" }
        let fields = token.split(separator: "-", omittingEmptySubsequences: false)
        if fields.count == 3, fields[0].count == 4, fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isDigit) }) {
            let numbers = fields.map { Int($0) ?? 0 }
            parts.date = try JournalDate(year: numbers[0], month: numbers[1], day: numbers[2])
            parts.dateText = token
            rest = rest.dropFirst(token.count)
            try separate()
        }
        if rest.first == "\"" {
            guard let close = rest.dropFirst().firstIndex(of: "\"") else { throw refuse("a label is not closed") }
            parts.label = String(rest[rest.index(after: rest.startIndex) ..< close])
            rest = rest[rest.index(after: close)...]
            if isLotName, rest.drop(while: { $0 == " " }).first != "," {
                rest = rest.drop { $0 == " " || $0 == "\t" }
            } else {
                try separate()
            }
        }
        let cost = rest.reversed().drop { $0 == " " || $0 == "\t" }.count
        guard rest.first != "\"" else {
            throw refuse("cost basis parts must be in this order (if present): {DATE, \"LABEL\", COST}")
        }
        if cost > 0 { parts.cost = rest.prefix(cost) }
        return parts
    }

    /// Where the lot annotations of an amount field stand, and where the
    /// field's comment opens: at the first `;` that is not inside braces or
    /// a Ledger label, since a label may hold one, as hledger reads it.
    ///
    /// A piece left open is no annotation, and the amount it stands in is
    /// refused as one (`parseShapedAmount`).
    static func scanAmountField(_ field: String) -> AmountFieldScan {
        var scan = AmountFieldScan()
        var index = field.startIndex
        var segment = field.startIndex
        var asserting = false
        // Where the last piece passed over whole ends, for a `(` straight
        // after it to be told from one inside a symbol.
        var passed = field.startIndex
        while index < field.endIndex {
            var piece: (kind: AnnotationPiece?, end: String.Index?) = (nil, nil)
            switch field[index] {
            case ";":
                scan.comment = index
                return scan
            case _ where asserting:
                break
            case "=":
                asserting = true
            case "@":
                segment = field.index(after: index)
            default:
                piece = Self.piece(
                    at: index, in: field, after: field[segment ..< index],
                    afterCost: segment > field.startIndex, passed: passed,
                )
            }
            if let kind = piece.kind, let end = piece.end {
                scan.pieces.append((kind, index ..< end))
                if kind == .virtualCost { segment = end }
                if kind == .note, field[index ..< end].dropFirst().contains("(") {
                    scan.problem = "a label holds no '('"
                }
            }
            if let end = piece.end { passed = end }
            index = piece.end ?? field.index(after: index)
        }
        return scan
    }

    /// What the character at `index` opens, and where it ends: an
    /// annotation, or a quoted symbol or a parenthesised group to pass over
    /// whole, with no kind. `before` is what the amount or cost the character
    /// stands in writes in front of it.
    ///
    /// A `(` is a Ledger label, and a `((` a valuation expression, only
    /// after a whole amount, `10 AAPL (first)` or `$10 ((5))`: straight after
    /// a bare number it opens the commodity, `10 (A)`, after an operator or
    /// at the start of the field it groups an amount expression, `(($1))`,
    /// and straight after a symbol it is the symbol's. A `[` after a bare
    /// number opens the commodity too, `1 [q]`, so `10 [2024-01-10]` is
    /// refused as hledger refuses it. Ledger's virtual cost `(@)` stands
    /// where a cost may: after a whole amount that has none yet. After a
    /// cost it is a label, `10 ABC @ 5 EUR (@)`, as hledger reads it.
    ///
    /// `afterCost` says whether a cost was written before `index`, and
    /// `passed` is where the last piece passed over whole ends.
    private static func piece(
        at index: String.Index, in field: String, after before: Substring, afterCost: Bool, passed: String.Index,
    ) -> (kind: AnnotationPiece?, end: String.Index?) {
        let rest = field[index...]
        let close = { (end: String) in rest.range(of: end)?.upperBound }
        switch field[index] {
        case "\"":
            // A quoted symbol: an operator inside is its own, a `;` is not.
            // The label is spelled out: a trailing closure resolves to
            // `firstIndex(outsideQuotes:)`, which reads the quote itself.
            let end = rest.dropFirst().firstIndex(where: { $0 == "\"" || $0 == ";" })
            return (nil, end.flatMap { field[$0] == "\"" ? field.index(after: $0) : nil })
        case "(" where followsSymbol(index, in: field, passed: passed),
             "[" where followsSymbol(index, in: field, passed: passed) || !isLabelOpening(after: before):
            return (nil, nil)
        case "{": return (.basis, closingBrace(in: rest))
        case "[": return (.date, close("]"))
        case "(" where (rest.hasPrefix("(@)") || rest.hasPrefix("(@@)")) && !afterCost && isLabelOpening(after: before):
            return (.virtualCost, close(")"))
        case "(" where rest.hasPrefix("((") && isLabelOpening(after: before): return (.valuation, close("))"))
        case "(" where isLabelOpening(after: before): return (.note, close(")"))
        case "(":
            var depth = 0
            let end = rest.firstIndex(where: { character in
                depth += character == "(" ? 1 : character == ")" ? -1 : 0
                return depth == 0 || character == ";"
            })
            return (nil, end.flatMap { field[$0] == ")" ? field.index(after: $0) : nil })
        default:
            return (nil, nil)
        }
    }

    /// The end of the `{…}` or `{{…}}` that `text` opens, past a quoted
    /// label, or `nil` when it is not closed.
    private static func closingBrace(in text: Substring) -> String.Index? {
        let total = text.dropFirst().first == "{"
        var quoted = false
        var index = text.index(text.startIndex, offsetBy: total ? 2 : 1)
        while index < text.endIndex {
            let character = text[index]
            if character == "\"" { quoted.toggle() }
            if !quoted, character == "}" {
                let next = text.index(after: index)
                guard total else { return next }
                return next < text.endIndex && text[next] == "}" ? text.index(after: next) : nil
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Whether the character at `index` stands straight after a bare
    /// symbol's character, with no space between: `E(R)` is a symbol, as
    /// hledger reads it, and so is `)(]E(R)`, and `ABC[2026-01-15]` is
    /// none. A closing delimiter is the symbol's unless it closes the piece
    /// that ends at `passed`, `{$50}(first)`.
    private static func followsSymbol(_ index: String.Index, in field: String, passed: String.Index) -> Bool {
        guard index > field.startIndex else { return false }
        let previous = field[field.index(before: index)]
        return !previous.isWhitespace && !previous.isNumber && !(index == passed && ")]}\"".contains(previous))
    }

    /// Whether a `(` after `before`, what its segment of the field holds in
    /// front of it, opens a Ledger label: it follows a closing delimiter or
    /// a commodity, rather than an operator or a number with no commodity.
    private static func isLabelOpening(after before: Substring) -> Bool {
        let written = before.reversed().drop { $0 == " " || $0 == "\t" }
        guard let last = written.first, !"+-*/".contains(last) else { return false }
        guard last.isNumber || ".,_'".contains(last) else { return true }
        let operand = written.prefix { !"+*/(".contains($0) }
        return operand.contains { !$0.isNumber && !" \t.,_'+-".contains($0) }
    }

    private static func pieceName(_ kind: AnnotationPiece) -> String {
        switch kind {
        case .basis: "{} cost basis"
        case .date: "[DATE]"
        case .note: "(NOTE)"
        case .virtualCost, .valuation: "cost"
        }
    }
}
