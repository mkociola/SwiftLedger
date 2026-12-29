# Contributing

## Development setup

### Pre-commit hooks

This project uses [pre-commit](https://pre-commit.com)

Install [uv](https://docs.astral.sh/uv/) if you don't have it:

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
```

Install pre-commit with the [pre-commit-uv](https://github.com/thibaudcolas/pre-commit-uv) backend:

```bash
uv tool install pre-commit --with pre-commit-uv
```

Install the git hooks:

```bash
pre-commit install
```

Hooks run automatically on `git commit`. To run them manually across all files:

```bash
pre-commit run --all-files
```

> The first run will be slower while pre-commit bootstraps its hook environments.

### Tests

```bash
git submodule update --init --checkout --depth 1 Examples/hledger
swift test
```

The submodule holds hledger's own example journals (see "hledger's examples"
below). Without it the tests that read them are skipped.

## The example journal

`Examples/sample.ledger` is the journal the README points a reader at, and
`Tests/SwiftLedgerTests/ExampleJournalTests.swift` reads it straight from the
repository, so editing the file is enough to test it. Any change to what the
parser reads or the serializer writes comes with both:

- an entry in the example, under a commented section that says what the entry
  shows and why it is valid, laid out from what the file already shows: amounts
  start at the same column and the negative sign sits on the same side of the
  commodity, because the file teaches SwiftLedger the style it rebuilds entries
  in;
- an assertion in the `example journal` suite that the entry parses to what its
  comment claims, so the example cannot drift from the parser unnoticed.

The suite keeps its tests in topic files named after the example's commented
sections, `ExampleJournalTests+<Topic>.swift`, each an extension of
`ExampleJournalTests`. A new assertion goes in the file for its topic, or in a
new topic file, and never in `ExampleJournalTests.swift` itself, so that
branches merged one after another spread their additions over small files
instead of pushing one past SwiftLint's length limits.

The example has to keep parsing and serialising byte for byte, and any balance
assertion it carries has to be the balance its own entries produce, because a
failed assertion is reported by `Ledger.checkBalanceAssertions()` rather than
refusing the load. Its `assert` rules have to hold for the same reason, as
`Ledger.checkAssertRules(today:)` reports them.

## hledger conformance

hledger is the reference for how a journal is read. The journals under
`Tests/SwiftLedgerTests/Conformance/` are each kept beside what hledger made
of them, and `HledgerConformanceTests` reads every journal with
`JournalParser` and compares the two: every transaction as `Ledger` gives it
and hledger's `print --lots -x` shows it, each posting, amount, cost, lot and
assertion with the lot reading hledger tags it with, then the flat balance
report and the lots it holds. A journal hledger refuses even with its checks
off has to be refused too, and one only its checks refuse has to load and
report a failure from `checkBalanceAssertions()`, `checkAssertRules(today:)`
or `checkLots()`.

The tests never run hledger. The fixtures are generated once and committed:

```bash
brew install hledger jq
Scripts/hledger-fixtures.sh
```

The script needs the `Examples/hledger` submodule. To regenerate only the
fixtures of the journals kept here, run `Scripts/hledger-fixtures.sh
conformance`.

The script writes `NAME.print.json` and `NAME.balance.json` for a journal
hledger reads, with `NAME.lots.json` where showing lots changes the balance
report, `NAME.check.txt` for one only its checks refuse, or `NAME.error.txt`
for one it refuses either way, and records the hledger
version in `hledger-version.txt`. CI regenerates them and fails if a fixture
differs, so a fixture cannot be edited by hand and a new hledger release that
reads a journal differently shows up as a diff. The version file itself is not
compared: the runner's hledger may be a patch release away from yours, and
only a different reading is a failure.

A journal SwiftLedger is known to read differently is named in
`knownDivergences` at the top of the test. Its case then passes only while the
divergence remains, so fixing one means removing its name, and the list is the
distance to hledger the repository currently admits to.

To pin down a behaviour: write the smallest journal that shows it, run the
script, commit the fixtures, and add the name to `knownDivergences` if the
test fails. A file whose name starts with `_` is a part other journals
`include`, not a case of its own.

### hledger's examples

`HledgerExampleTests` makes the same comparison over every journal in the
`examples/` directory of hledger's repository, which is a submodule at
`Examples/hledger`, pinned to a release. Their fixtures are under
`Tests/SwiftLedgerTests/HledgerExamples/`, at the path the journal has under
`examples/`, and the suite has a `knownDivergences` of its own. The CSV,
timeclock and timedot examples are left out: they are not journals.

hledger is GPL licensed and SwiftLedger is not, which is one reason the
journals are a submodule and not copies. `.gitmodules` sets `update = none` on
it because SwiftPM clones the submodules of every package it checks out, and an
app that depends on SwiftLedger has no use for hledger's source. That is also
why a plain `git submodule update --init` skips it and `--checkout` is needed.

To move to a newer hledger release, check out its tag in the submodule and run
`Scripts/hledger-fixtures.sh examples`:

```bash
git -C Examples/hledger fetch --depth 1 origin tag 2.0.3
git -C Examples/hledger checkout 2.0.3
Scripts/hledger-fixtures.sh examples
```
