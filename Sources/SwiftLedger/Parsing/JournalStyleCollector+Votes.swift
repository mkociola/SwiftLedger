// MARK: - Counting what a journal's amounts show

import Foundation

extension JournalStyleCollector {
    /// The most frequent fraction-digit count, ties going to the longer one.
    ///
    /// Paired with `CommodityFormat.maxFractionDigits`, which takes the largest
    /// count instead: the two answer different questions for different
    /// callers, so both are recorded.
    ///
    /// The mode rather than the maximum, because one `$0.333` in a file of
    /// `$1,234.50` is an odd amount, not a house style, and taking the maximum
    /// would write every other amount as `$1,234.500`. The odd amount is still
    /// written in full: `CommodityFormat.fractionDigits` is a floor.
    static func mostCommon(_ counts: [Int: Int]) -> Int {
        counts.max { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key < rhs.key
        }?.key ?? 0
    }

    /// Whether to write separators, counting only amounts big enough to carry
    /// one: `$150.00` is not evidence either way, and in a file of `$1,234.50`
    /// there are far more of those than there are four-digit amounts.
    ///
    /// Ties go to grouping. Typing a separator is a deliberate act and leaving
    /// one out is what a hurried entry looks like, so a file that does both is
    /// likelier to mean the former.
    static func groups(separated: Int, unseparated: Int) -> Bool {
        separated > 0 && separated >= unseparated
    }

    /// The decimal mark one written number was read with: the mark that
    /// divided its own fraction, or failing that the counterpart of the mark
    /// it grouped with, since a number grouping with `.` divides with `,`.
    /// `nil` for a number that wrote no mark at all, and for one grouping
    /// with `_`, `'` or a space alone, which says nothing about the other.
    static func decimalMark(of shape: NumberShape) -> Character? {
        shape.decimalMark ?? shape.groupMark.flatMap { $0 == "." || $0 == "," ? counterpart(of: $0) : nil }
    }

    /// The other of the two characters a number's marks are written with.
    /// `CommodityFormat.groupMark` states the same rule from the other end.
    static func counterpart(of mark: Character) -> Character {
        mark == "," ? "." : ","
    }

    /// The mark the most amounts wrote. There are two to choose between, so
    /// the count is between two numbers: `,` has to win outright, and a tie
    /// leaves `.`, which is the default and what SwiftLedger has always
    /// written. A commodity whose every amount abstained has no votes to
    /// count and is not asked.
    static func mostCommonMark(_ votes: [Character: Int]) -> Character {
        (votes[","] ?? 0) > (votes["."] ?? 0) ? "," : "."
    }

    /// The group mark the most grouped amounts wrote, ties going to the
    /// character that sorts first, so that the answer does not depend on
    /// the order of a dictionary.
    static func mostCommonGroupMark(_ votes: [Character: Int]) -> Character? {
        votes.max { lhs, rhs in lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key }?.key
    }
}
