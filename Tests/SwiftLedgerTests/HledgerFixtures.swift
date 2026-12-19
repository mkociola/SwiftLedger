import Foundation

// MARK: - The fixture format

/// The projection of hledger's `print -O json` that the script writes.
struct HledgerTransaction: Decodable {
    var date: String
    var date2: String?
    var status: String
    var code: String
    var description: String
    var postings: [HledgerPosting]
}

struct HledgerPosting: Decodable {
    var account: String
    var kind: String
    var status: String
    var date: String?
    var date2: String?
    var amounts: [HledgerAmount]
    var assertion: HledgerAssertion?
    /// How hledger's lot engine read the posting, `acquire`, `dispose`,
    /// `transfer-from`, `transfer-to` or `gain`, where it read it as one.
    var ptype: String?
    /// Whether hledger generated the posting: a gain it worked out, or the
    /// zero posting `print --lots` moves a lot posting's assertion to.
    var generated: Bool?
    /// Whether the posting is one part of a posting that took from several
    /// lots, split per lot.
    var split: Bool?
    /// Whether the posting only carries the assertion `print --lots` moved
    /// off the lot posting before it, to the parent account.
    var parentAssertion: Bool?

    var delimitedAccount: String {
        switch kind {
        case "VirtualPosting": "(\(account))"
        case "BalancedVirtualPosting": "[\(account)]"
        default: account
        }
    }
}

struct HledgerAmount: Decodable {
    var commodity: String
    var mantissa: Int
    var places: Int
    var cost: HledgerCost?
    var basis: HledgerBasis?

    var quantity: Decimal {
        decimal(mantissa, places)
    }
}

/// The lot an amount belongs to, where hledger has one: what the file wrote,
/// with the cost of an acquisition that writes none taken from its price.
struct HledgerBasis: Decodable {
    var date: String?
    var label: String?
    var commodity: String?
    var mantissa: Int?
    var places: Int?

    var quantity: Decimal? {
        mantissa.map { decimal($0, places ?? 0) }
    }
}

struct HledgerCost: Decodable {
    var total: Bool
    var commodity: String
    var mantissa: Int
    var places: Int

    var quantity: Decimal {
        decimal(mantissa, places)
    }
}

struct HledgerAssertion: Decodable {
    var commodity: String
    var mantissa: Int
    var places: Int
    var total: Bool
    var inclusive: Bool

    var quantity: Decimal {
        decimal(mantissa, places)
    }
}

/// One row of `balance --flat -N -O json`.
struct HledgerBalanceRow: Decodable {
    var account: String
    var amounts: [HledgerAmount]
}

/// hledger's exact decimal: an integer mantissa and the number of places
/// after the point, which is what keeps the comparison free of rounding.
func decimal(_ mantissa: Int, _ places: Int) -> Decimal {
    Decimal(sign: mantissa < 0 ? .minus : .plus, exponent: -places, significand: Decimal(abs(mantissa)))
}
