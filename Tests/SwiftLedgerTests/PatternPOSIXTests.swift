import Foundation
@testable import SwiftLedger
import Testing

/// A query's regular expression is read as hledger 2.0 reads it, the
/// accounts each matches taken from `hledger bal acct:PATTERN` and listed
/// with `|` between them.
@Suite("POSIX regular expressions") struct PatternPOSIXTests {
    static let accounts = ["a1", "b-c", "d]e", #"f\g"#, "Hi There", "z"]

    @Test(arguments: [
        (#"\d"#, "d]e"),
        (#"[\d]"#, #"d]e|f\g"#),
        (#"\w-"#, ""),
        (#"[\]"#, #"f\g"#),
        (#"\D"#, "d]e"),
        (#"\1"#, "a1"),
        (#"\-"#, "b-c"),
        (#"\bc"#, "b-c"),
        (#"\<b"#, "b-c"),
        (#"\`a"#, "a1"),
        (#"\z"#, "z"),
        ("[[:digit:]]", "a1"),
        ("[[:punct:]]", #"b-c|d]e|f\g"#),
        ("[[:space:]]", "Hi There"),
        ("[]x]", "d]e"),
        ("[^]a-z]", #"a1|b-c|f\g|Hi There"#),
        ("b[-]c", "b-c"),
    ] as [(String, String)])
    func `a pattern matches the accounts hledger matches`(pattern: String, matched: String) throws {
        let regex = try Pattern(pattern)
        let found = Self.accounts.filter { regex.matches($0) }
        #expect(found == matched.split(separator: "|").map(String.init))
    }
}
