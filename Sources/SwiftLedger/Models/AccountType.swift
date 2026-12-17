import Foundation

/// The five standard account types in double-entry bookkeeping, plus
/// `.unclassified` for accounts whose name does not follow a recognised convention.
///
/// hledger 2.0 also separates five subtypes out of these, which
/// `DetailedAccountType` holds, each reported under its `base` here.
public enum AccountType: String, Sendable, Codable, Hashable, CaseIterable {
    /// Economic resources (e.g. Cash, Inventory). Normal balance: positive.
    case asset
    /// Obligations owed (e.g. Loans, Accounts Payable). Normal balance: negative.
    case liability
    /// Owner's residual interest (e.g. Retained Earnings). Normal balance: negative.
    case equity
    /// Income earned (e.g. Sales, Service Income). Normal balance: negative.
    case revenue
    /// Costs incurred (e.g. Rent, Salaries). Normal balance: positive.
    case expense
    /// Root account name did not match any recognised convention.
    case unclassified
}

public extension AccountType {
    /// Infers the account type from the account name, by the patterns
    /// hledger 2.0 infers its types from, ignoring case: `assets` or `asset`,
    /// `liabilities`, `liability`, `debts` or `debt`, `equity`, `income`,
    /// `incomes`, `revenue` or `revenues`, `expenses` or `expense`, as the
    /// whole first segment. Anything else is `.unclassified`.
    ///
    /// This reads the name alone. `Ledger.accounts` types an account by its
    /// `account` declarations first, and by a parent's, as hledger does
    /// (`Ledger.detailedType(of:)`).
    static func inferred(from accountName: String) -> AccountType {
        DetailedAccountType.inferred(from: accountName)?.base ?? .unclassified
    }

    /// The sign multiplier used when displaying this account type in reports.
    ///
    /// - `+1`: display at face value (assets, expenses)
    /// - `-1`: negate for display (liabilities, equity, revenue)
    var displaySign: Decimal {
        switch self {
        case .asset, .expense, .unclassified: 1
        case .liability, .equity, .revenue: -1
        }
    }
}
