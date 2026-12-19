import Foundation

extension Query {
    /// Reads a query written as on hledger's command line: terms separated by
    /// spaces, a term holding spaces quoted in `'` or `"`, whole or after its
    /// prefix (`'desc:x y'`, `desc:'x y'`). A backslash escapes nothing
    /// (`terms(_:)`).
    ///
    /// - Throws: `QueryError` for a term hledger refuses: a pattern that is
    ///   no regular expression, an amount, depth, status, type or period it
    ///   cannot read, and `date:`, `balance:` or `change:` where hledger
    ///   does not allow them.
    init(parsing text: some StringProtocol) throws {
        self = try Self.combine(Self.terms(text).map(Self.term))
        try validate(inOr: false, nested: false)
    }

    /// The terms of `text`, as hledger 2.0 splits a query. A quote opens a
    /// quoted term only at the start of a term or straight after a query
    /// prefix, `::` included, `not:` or not, and only where it is closed; anywhere else it
    /// is a character of the term, so `desc:a' 'b` is the two terms `desc:a'`
    /// and `'b`. Text written straight after a closing quote ends the query:
    /// hledger reads nothing from there on.
    static func terms(_ text: some StringProtocol) -> [String] {
        var terms: [String] = []
        var rest = Substring(text)
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            guard !rest.isEmpty else { return terms }
            var prefix = rest.hasPrefix("not:") ? "not:" : ""
            let name = rest.dropFirst(prefix.count).prefix { $0 != ":" && $0 != " " && $0 != "\t" }
            if prefixed[String(name)] != nil, rest.dropFirst(prefix.count + name.count).first == ":" {
                prefix += String(name) + ":"
            } else if rest.dropFirst(prefix.count).hasPrefix("::") {
                prefix += "::"
            }
            let quoted = rest.dropFirst(prefix.count)
            let close = quoted.first.flatMap { "'\"".contains($0) ? quoted.dropFirst().firstIndex(of: $0) : nil }
            if let close {
                terms.append(prefix + quoted.dropFirst()[..<close])
                rest = quoted[quoted.index(after: close)...]
                guard rest.first.map({ $0 == " " || $0 == "\t" }) ?? true else { return terms }
            } else {
                let word = rest.prefix { $0 != " " && $0 != "\t" }
                terms.append(String(word))
                rest = rest.dropFirst(word.count)
            }
        }
    }

    /// The words of a boolean query, quotes taken off what they group, and
    /// a parenthesis outside quotes a word of its own.
    static func words(_ text: some StringProtocol) -> [String] {
        var words: [String] = []
        var word: String?
        var quote: Character?
        for char in text {
            if let open = quote {
                if char == open { quote = nil } else { word = (word ?? "") + String(char) }
            } else if char == "'" || char == "\"" {
                quote = char
                word = word ?? ""
            } else if char == " " || char == "\t" {
                if let done = word { words.append(done) }
                word = nil
            } else if char == "(" || char == ")" {
                if let done = word { words.append(done) }
                words.append(String(char))
                word = nil
            } else {
                word = (word ?? "") + String(char)
            }
        }
        if let done = word { words.append(done) }
        return words
    }

    /// Space-separated terms combined as hledger combines them: the
    /// description terms with OR, the account terms with OR, the status
    /// terms with OR, and those groups and every other term with AND. A
    /// negated account or description term is one of the others.
    static func combine(_ terms: [Query]) -> Query {
        var descriptions: [Query] = [], accounts: [Query] = [], statuses: [Query] = [], others: [Query] = []
        for term in terms {
            switch term {
            case .description: descriptions.append(term)
            case .account: accounts.append(term)
            case .status: statuses.append(term)
            default: others.append(term)
            }
        }
        let groups = [descriptions, accounts, statuses].filter { !$0.isEmpty }.map { $0.count == 1 ? $0[0] : .or($0) }
        let all = groups + others
        return all.count == 1 ? all[0] : .and(all)
    }

    /// How deep a query may nest, in `not:` prefixes or in the parentheses
    /// of a boolean query. A query is read, checked and matched by functions
    /// that call themselves once for each level, and an `assert` line in a
    /// file anyone may have written could nest thousands and run the stack
    /// out, so one nested deeper than any written by hand is refused.
    private static let nestingLimit = 50

    private static var nestsTooDeeply: QueryError {
        QueryError("a query nests more than \(nestingLimit) deep")
    }

    /// One term.
    static func term(_ word: String) throws -> Query {
        var rest = word[...]
        var negations = 0
        while rest.hasPrefix("not:") {
            rest = rest.dropFirst(4)
            negations += 1
            guard negations <= nestingLimit else { throw nestsTooDeeply }
        }
        guard negations == 0 else {
            return try (0 ..< negations).reduce(term(String(rest))) { negated, _ in .not(negated) }
        }
        if word.hasPrefix("::") { return try find(word.dropFirst(2)) }
        guard let colon = word.firstIndex(of: ":"), let read = prefixed[String(word[..<colon])] else {
            return try .account(Pattern(word))
        }
        return try read(word[word.index(after: colon)...])
    }

    private static let prefixed: [String: @Sendable (Substring) throws -> Query] = [
        "acct": { try .account(Pattern($0)) },
        "desc": { try .description(Pattern($0)) },
        "payee": { try .payee(Pattern($0)) },
        "note": { try .note(Pattern($0)) },
        "code": { try .code(Pattern($0)) },
        "cur": { try .commodity(Pattern($0, whole: true)) },
        "tag": { value in
            let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return try .tag(name: Pattern(parts[0]), value: parts.count > 1 ? Pattern(parts[1]) : nil)
        },
        "status": { value in
            guard let status = ["": ClearingStatus.unmarked, "!": .pending, "*": .cleared][String(value)] else {
                throw QueryError("could not parse \"\(value)\" as a status (should be *, ! or empty)")
            }
            return .status(status)
        },
        // hledger 2.0 reads only `real:` and `real:1` as real.
        "real": { .real($0.isEmpty || $0 == "1") },
        "type": { value in
            let codes = Set(value.uppercased())
            guard !codes.isEmpty, codes.isSubset(of: Set("ALERXCVGUM")) else {
                throw QueryError("could not parse \"\(value)\" as an account type code")
            }
            return .type(codes)
        },
        "amt": { try .amount(AmountTest($0)) },
        "balance": { try .balance(AmountTest($0)) },
        "change": { try .change(AmountTest($0)) },
        "date": { try .date(period($0)) },
        "date2": { try .date2(period($0)) },
        "depth": { value in
            let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let depth = parts.last.flatMap({ Int(wholeNumber: $0) }), depth >= 0 else {
                throw QueryError("could not parse depth \"\(value)\": it should be a whole number, 0 or more")
            }
            return try .depth(parts.count > 1 ? Pattern(parts[0]) : nil, depth)
        },
        "find": { try find($0) },
        "expr": { try boolean($0) },
        "any": { try .anyPosting(boolean($0)) },
        "all": { try .allPostings(boolean($0)) },
    ]

    private static func period(_ text: Substring) throws -> PeriodExpression {
        guard !text.isEmpty, let period = PeriodExpression(text) else {
            throw QueryError("could not parse this as a period expression: \(text)")
        }
        return period
    }

    private static func find(_ text: Substring) throws -> Query {
        try .find(Pattern(text), PeriodExpression(text).flatMap { $0.interval == nil ? $0 : nil })
    }

    // MARK: - Boolean queries

    /// Reads `expr:`'s query: terms joined by `and`, `or` and `not` in any
    /// case, grouped by parentheses, `not` binding tightest and `or` loosest.
    /// Terms written side by side combine as space-separated terms do. A
    /// keyword with nothing after it, at the end or before a closing
    /// parenthesis, is no operator: hledger reads it as an account term, so
    /// `not` alone matches an account named `not`. A closing parenthesis
    /// that closes nothing ends the query, and hledger reads nothing after
    /// it; a query with no term matches everything.
    private static func boolean(_ text: Substring) throws -> Query {
        var tokens = words(text)[...]
        let query = tokens.first.map { $0 != ")" } ?? false ? try disjunction(&tokens, depth: 0) : .and([])
        guard tokens.first.map({ $0 == ")" }) ?? true else {
            throw QueryError("could not parse the boolean query \(text)")
        }
        return query
    }

    private static func disjunction(_ tokens: inout ArraySlice<String>, depth: Int) throws -> Query {
        var terms = try [conjunction(&tokens, depth: depth)]
        while isOperator("or", tokens) {
            tokens.removeFirst()
            try terms.append(conjunction(&tokens, depth: depth))
        }
        return terms.count == 1 ? terms[0] : .or(terms)
    }

    private static func conjunction(_ tokens: inout ArraySlice<String>, depth: Int) throws -> Query {
        var terms: [Query] = []
        var group: [Query] = []
        while let token = tokens.first, token != ")", !isOperator("or", tokens) {
            if isOperator("and", tokens) {
                guard !group.isEmpty || terms.isEmpty else { throw QueryError("a boolean query is missing a term") }
                tokens.removeFirst()
                terms.append(combine(group))
                group = []
            } else {
                try group.append(negation(&tokens, depth: depth))
            }
        }
        guard !group.isEmpty else { throw QueryError("a boolean query is missing a term") }
        terms.append(combine(group))
        return terms.count == 1 ? terms[0] : .and(terms)
    }

    /// `not` takes one term or group and never another `not`, which hledger
    /// refuses.
    private static func negation(_ tokens: inout ArraySlice<String>, depth: Int) throws -> Query {
        if isOperator("not", tokens) {
            tokens.removeFirst()
            guard !isOperator("not", tokens) else { throw QueryError("a boolean query negates a negation") }
            return try .not(negation(&tokens, depth: depth))
        }
        let token = tokens.removeFirst()
        guard token == "(" else { return try term(token) }
        guard depth < nestingLimit else { throw nestsTooDeeply }
        let inner = try disjunction(&tokens, depth: depth + 1)
        guard tokens.first == ")" else { throw QueryError("a boolean query has an unclosed parenthesis") }
        tokens.removeFirst()
        return inner
    }

    /// Whether the next token is `keyword` used as an operator, so followed
    /// by something it can apply to.
    private static func isOperator(_ keyword: String, _ tokens: ArraySlice<String>) -> Bool {
        guard tokens.first?.lowercased() == keyword else { return false }
        let next = tokens.dropFirst().first
        return next != nil && next != ")"
    }

    // MARK: - Where terms may stand

    /// Refuses `date:` inside OR, and `balance:` or `change:` anywhere but
    /// joined by AND, `not:` in front of one included, as hledger does: what
    /// either would mean there is not one report.
    private func validate(inOr: Bool, nested: Bool) throws {
        switch self {
        case let .and(terms): try terms.forEach { try $0.validate(inOr: inOr, nested: nested) }
        case let .or(terms): try terms.forEach { try $0.validate(inOr: true, nested: true) }
        case .not(.balance) where !nested, .not(.change) where !nested: return
        case let .not(term), let .anyPosting(term), let .allPostings(term):
            try term.validate(inOr: inOr, nested: true)
        case .date where inOr, .date2 where inOr:
            throw QueryError("sorry, using date: in OR expressions is not supported.")
        case .balance where nested, .change where nested:
            throw QueryError(
                "change: and balance: can only be combined with other query terms by AND "
                    + "(not inside OR, a negated group, any: or all:)",
            )
        default: return
        }
    }
}
