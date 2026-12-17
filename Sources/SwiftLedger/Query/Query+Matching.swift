import Foundation

/// A posting as a query sees it: with the entry it is in, the dates it is
/// reported on, the tags it carries and its account's type.
///
/// hledger gives a posting the tags of its own comment, of its entry's
/// comment, of its account's declarations, parents included, and of its
/// commodity's; it does not give it the tags of the other postings of its
/// entry.
struct QueryPosting {
    let transaction: Transaction
    let posting: Posting
    /// The account hledger 2.0 reports the posting under: a lot posting's
    /// lot subaccount (`Ledger.lotAccount(of:formats:)`), else its own.
    let account: String
    let tags: [Tag]
    let type: DetailedAccountType?
    /// The amount and its cost as hledger displays them (`displayed`).
    let amountText: String

    var date: JournalDate {
        posting.date ?? transaction.date
    }

    var date2: JournalDate {
        posting.date2 ?? transaction.auxDate ?? date
    }

    /// The description's two halves around its first `|`, as hledger splits
    /// a payee from a note; with no `|`, both are the whole description.
    var payee: String {
        transaction.description.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespaces)
    }

    var note: String {
        transaction.description.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).last
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// The text `find:` searches, as hledger 2.0 searches it: the account
    /// name, the amount as displayed, the comments, the entry's description
    /// and code, and every tag's name and value. The status is not text.
    var text: [String] {
        [account, amountText, transaction.description, transaction.code ?? ""]
            + [posting.comment, transaction.comment].compactMap(\.self)
            + posting.trailingComments + transaction.leadingComments
            + tags.flatMap { [$0.name, $0.value] }
    }
}

extension QueryPosting {
    /// The posting's amount, then its cost after `@` or `@@`, each in its
    /// commodity's style, the sign after a symbol written in front, as
    /// hledger displays an amount: `$-1,000.50 @ EUR 2.00`.
    ///
    /// hledger shows each amount at the decimal places it was written with;
    /// SwiftLedger keeps no such count, so it shows the places of the
    /// commodity's style, which a file writing its amounts alike agrees with.
    static func displayed(_ posting: Posting, formats: [String: CommodityFormat]) -> String {
        func display(_ amount: Amount) -> String {
            let format = formats[amount.commodity] ?? .default(for: amount.commodity)
            let number = (amount.quantity < 0 ? "-" : "") + format.render(abs(amount.quantity))
            let symbol = JournalParser.written(symbol: amount.commodity)
            if symbol.isEmpty { return number }
            if !amount.commodityIsPrefix { return "\(number) \(symbol)" }
            return symbol + (format.separatesPrefixCommodity ? " " : "") + number
        }
        return switch posting.price {
        case nil: display(posting.amount)
        case let .perUnit(cost): "\(display(posting.amount)) @ \(display(cost))"
        case let .total(cost): "\(display(posting.amount)) @@ \(display(cost))"
        }
    }
}

extension Query {
    /// Whether the query selects the posting at `index` of `entry`, the
    /// postings of one transaction, relative dates read from `today`.
    func matches(_ index: Int, of entry: [QueryPosting], today: JournalDate) -> Bool {
        let item = entry[index]
        switch self {
        case let .and(terms): return terms.allSatisfy { $0.matches(index, of: entry, today: today) }
        case let .or(terms): return terms.contains { $0.matches(index, of: entry, today: today) }
        case let .not(term): return !term.matches(index, of: entry, today: today)
        case let .anyPosting(term): return entry.indices.contains { term.matches($0, of: entry, today: today) }
        case let .allPostings(term): return entry.indices.allSatisfy { term.matches($0, of: entry, today: today) }
        case let .date(period): return period.contains(item.date, today: today)
        case let .date2(period): return period.contains(item.date2, today: today)
        case let .find(pattern, period):
            return item.text.contains(where: pattern.matches) || period?.contains(item.date, today: today) == true
        // A `depth:` term at the top sets the report's depth instead
        // (`ReportQuery`). Anywhere else it selects the postings to an
        // account no deeper, as hledger 2.0 reads `not:depth:1`, and to
        // any account its pattern does not name.
        case let .depth(pattern, depth):
            return pattern.map { !$0.matches(item.posting.accountName) } ?? false
                || item.posting.accountName.split(separator: ":", omittingEmptySubsequences: false).count <= depth
        default: return matchesFields(of: item)
        }
    }

    /// The terms that read the posting's own fields.
    private func matchesFields(of item: QueryPosting) -> Bool {
        if let (pattern, field) = patternAndField(of: item) { return pattern.matches(field) }
        switch self {
        // A lot posting answers to its lot subaccount and to the account
        // the lot is in, as hledger 2.0 matches it.
        case let .account(pattern):
            return pattern.matches(item.account) || pattern.matches(item.posting.accountName)
        case let .tag(name, value):
            return item.tags.contains { tag in name.matches(tag.name) && value.map { $0.matches(tag.value) } ?? true }
        case let .status(status): return (item.posting.status ?? item.transaction.status) == status
        case let .real(real): return (item.posting.kind == .real) == real
        case let .type(codes):
            guard let type = item.type else { return false }
            return codes.contains(type.code) || codes.contains(type.parent.code)
        case let .amount(test): return test.passes(item.posting.amount)
        default: return true
        }
    }

    /// The pattern of a term that tests one text field, with that field.
    private func patternAndField(of item: QueryPosting) -> (Pattern, String)? {
        switch self {
        case let .description(pattern): (pattern, item.transaction.description)
        case let .payee(pattern): (pattern, item.payee)
        case let .note(pattern): (pattern, item.note)
        case let .code(pattern): (pattern, item.transaction.code ?? "")
        case let .commodity(pattern): (pattern, item.posting.amount.commodity)
        default: nil
        }
    }
}

extension PeriodExpression {
    /// Whether `date` falls in the expression's span.
    func contains(_ date: JournalDate, today: JournalDate) -> Bool {
        guard let span = try? span(today: today) else { return false }
        return span.start.map { date >= $0 } ?? true && span.end.map { date < $0 } ?? true
    }
}
