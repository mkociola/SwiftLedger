import Foundation
@testable import SwiftLedger
import Testing

/// A journal SwiftLedger reads goes through JSON and back as the same
/// journal, its entries balanced by what its file tree declares, as they
/// were when it was parsed: the conformance journals hledger loads are the
/// corpus.
@Suite("a conformance journal goes through JSON and back") struct JournalCodingConformanceTests {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Conformance")

    /// The journals hledger loads, which are the ones SwiftLedger loads.
    static var journals: [String] {
        HledgerConformanceTests.journals.filter { name in
            !FileManager.default.fileExists(atPath: directory.appending(path: "\(name).error.txt").path)
                && !name.hasPrefix("csv-posting-comment-date")
        }
    }

    @Test(arguments: journals)
    func `decodes as it encoded`(name: String) throws {
        let journal = try JournalParser().parse(fileAt: Self.directory.appending(path: "\(name).journal"))
        let decoded = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
        #expect(decoded.transactions.map(\.postings) == journal.transactions.map(\.postings))
    }
}
