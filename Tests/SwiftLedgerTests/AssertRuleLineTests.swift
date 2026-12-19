import Foundation
@testable import SwiftLedger
import Testing

/// A failing `assert` rule names the file and line it is written on, as
/// hledger 2.0 names them: `FILE:LINE:` heads its message, with no column,
/// which is how a failed check tells itself apart from a line it could not
/// read.
@Suite("assert rule lines") struct AssertRuleLineTests {
    static var failingRules: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("assert-rule") && $0.hasSuffix(".error.txt") }
            .map { String($0.dropLast(".error.txt".count)) }
            .filter { place(in: $0) != nil }
            .sorted()
    }

    private static var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Conformance")
    }

    /// The file and line hledger's message starts with, when it names no
    /// column.
    private static func place(in name: String) -> (file: String, line: Int)? {
        let message = try? String(contentsOf: directory.appending(path: "\(name).error.txt"), encoding: .utf8)
        guard let head = message?.split(separator: "\n").first?.dropFirst("hledger: Error: ".count) else { return nil }
        let parts = head.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].isEmpty, let line = Int(parts[1]) else { return nil }
        return (String(parts[0]), line)
    }

    @Test(arguments: failingRules)
    func `the first failing rule is where hledger says`(name: String) throws {
        let expected = try #require(Self.place(in: name))
        let journal = try JournalParser().parse(fileAt: Self.directory.appending(path: "\(name).journal"))
        let failure = try #require(Ledger(journal: journal).checkAssertRules(today: .epoch).first)
        #expect(failure.file?.lastPathComponent == expected.file)
        #expect(failure.lineNumber == expected.line)
    }

    @Test
    func `the corpus has failing rules`() {
        #expect(!Self.failingRules.isEmpty)
    }
}
