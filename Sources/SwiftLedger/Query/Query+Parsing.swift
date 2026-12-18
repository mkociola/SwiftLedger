import Foundation

extension Query {
    /// Reads a query written as on hledger's command line: terms separated by
    /// spaces, a term holding spaces quoted in `'` or `"`, whole or after its
    /// prefix (`'desc:x y'`, `desc:'x y'`). A backslash escapes nothing.
    ///
    /// - Throws: `QueryError` for a term hledger refuses: a pattern that is
    ///   no regular expression, an amount, depth, status, type or period it
    ///   cannot read, and `date:`, `balance:` or `change:` where hledger
    ///   does not allow them.
    init(parsing text: some StringProtocol) throws {
        self = try Self.combine(Self.words(text, splittingParentheses: false).map(Self.term))
        try validate(inOr: false, nested: false)
    }

    /// The words of `text`, quotes taken off what they group. Inside a
    /// boolean query a parenthesis outside quotes is a word of its own.
    static func words(_ text: some StringProtocol, splittingParentheses: Bool) -> [String] {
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
            } else if splittingParentheses, char == "(" || char == ")" {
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

    /// One term.
    static func term(_ word: String) throws -> Query {
        if word.hasPrefix("not:") { return try .not(term(String(word.dropFirst(4)))) }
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
        "real": { .real($0 != "0") },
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
            guard let depth = parts.last.flatMap({ Int($0) }), depth >= 0 else {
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
        guard let period = PeriodExpression(text), period.isEvaluable else {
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
    /// `not` alone matches an account named `not`.
    private static func boolean(_ text: Substring) throws -> Query {
        var tokens = words(text, splittingParentheses: true)[...]
        let query = try disjunction(&tokens)
        guard tokens.isEmpty else { throw QueryError("could not parse the boolean query \(text)") }
        return query
    }

    private static func disjunction(_ tokens: inout ArraySlice<String>) throws -> Query {
        var terms = try [conjunction(&tokens)]
        while isOperator("or", tokens) {
            tokens.removeFirst()
            try terms.append(conjunction(&tokens))
        }
        return terms.count == 1 ? terms[0] : .or(terms)
    }

    private static func conjunction(_ tokens: inout ArraySlice<String>) throws -> Query {
        var terms: [Query] = []
        var group: [Query] = []
        while let token = tokens.first, token != ")", !isOperator("or", tokens) {
            if isOperator("and", tokens) {
                guard !group.isEmpty || terms.isEmpty else { throw QueryError("a boolean query is missing a term") }
                tokens.removeFirst()
                terms.append(combine(group))
                group = []
            } else {
                try group.append(negation(&tokens))
            }
        }
        guard !group.isEmpty else { throw QueryError("a boolean query is missing a term") }
        terms.append(combine(group))
        return terms.count == 1 ? terms[0] : .and(terms)
    }

    /// `not` takes one term or group and never another `not`, which hledger
    /// refuses.
    private static func negation(_ tokens: inout ArraySlice<String>) throws -> Query {
        if isOperator("not", tokens) {
            tokens.removeFirst()
            guard !isOperator("not", tokens) else { throw QueryError("a boolean query negates a negation") }
            return try .not(negation(&tokens))
        }
        let token = tokens.removeFirst()
        guard token == "(" else { return try term(token) }
        let inner = try disjunction(&tokens)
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
        case let .not(term):
            if !nested, term.isRowTest { return }
            try term.validate(inOr: inOr, nested: true)
        case let .anyPosting(term), let .allPostings(term): try term.validate(inOr: inOr, nested: true)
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

    var isRowTest: Bool {
        switch self {
        case .balance, .change: true
        default: false
        }
    }
}
