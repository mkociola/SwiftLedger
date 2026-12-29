import Foundation
@testable import SwiftLedger
import Testing

/// hledger's own example journals, read as `HledgerConformanceTests` reads
/// the corpus kept here.
///
/// The corpus is written one behaviour at a time by whoever fixed it, so it
/// holds what somebody already thought of. These files were written by other
/// people for other reasons, which is what makes them worth reading. They come
/// from the submodule at `Examples/hledger`, pinned to one hledger release,
/// because they are GPL licensed and this package is not. `.gitmodules` sets
/// `update = none` on it, since SwiftPM otherwise clones a package's
/// submodules for everyone who depends on the package, so a checkout has to
/// ask for it by name and the test is skipped where it has not.
@Suite("hledger examples") struct HledgerExampleTests {
    /// Examples SwiftLedger does not yet read the way hledger does.
    static let knownDivergences: Set<String> = []

    /// Every journal among the examples, by its path under `examples/`. The
    /// extensions are the ones `Scripts/hledger-fixtures.sh` looks for.
    static let journals: [String] = {
        let extensions: Set = ["journal", "hledger", "ledger", "j", "j1", "journaldc", "dat"]
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? []
        return paths.filter { extensions.contains(($0 as NSString).pathExtension) }.sorted()
    }()

    private static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    private static let directory = tests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // repository root
        .appending(path: "Examples/hledger/examples")

    /// A checkout without the submodule skips the comparison, which is fine
    /// on a contributor's machine and would hide it on CI, where GitHub
    /// Actions sets `CI`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "only CI has to have the examples"))
    func `CI never skips the examples`() {
        #expect(!Self.journals.isEmpty)
    }

    @Test(
        .enabled(
            if: !journals.isEmpty,
            "run `git submodule update --init --checkout Examples/hledger` to fetch hledger's examples",
        ),
        arguments: journals,
    )
    func `reads the example as hledger does`(path: String) throws {
        try withKnownIssue("SwiftLedger does not yet read \(path) as hledger does") {
            try HledgerConformanceTests.compare(
                path, at: Self.directory.appending(path: path),
                with: Self.tests.appending(path: "HledgerExamples/\(path)"),
                year: 2026, // The one Scripts/hledger-fixtures.sh gives hledger.
            )
        } when: {
            Self.knownDivergences.contains(path)
        }
    }
}
