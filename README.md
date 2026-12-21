# SwiftLedger

[![Build & Test](https://github.com/mkociola/SwiftLedger/actions/workflows/ci.yml/badge.svg)](https://github.com/mkociola/SwiftLedger/actions/workflows/ci.yml)
[![Lint & Format](https://github.com/mkociola/SwiftLedger/actions/workflows/pre-commit.yml/badge.svg)](https://github.com/mkociola/SwiftLedger/actions/workflows/pre-commit.yml)
[![Conventional Commits](https://github.com/mkociola/SwiftLedger/actions/workflows/conventional-commits.yml/badge.svg)](https://github.com/mkociola/SwiftLedger/actions/workflows/conventional-commits.yml)

A plain-text accounting library for Swift, implementing the [plain-text accounting](https://plaintextaccounting.org) (PTA) model popularised by [ledger-cli](https://ledger-cli.org) and [hledger](https://hledger.org).

SwiftLedger parses `.ledger` / `.journal` files, enforces double-entry balance rules, and provides balance queries, reports, and persistence — designed to be embedded in iOS and macOS apps.

> **Compatibility:** SwiftLedger reads a journal the way hledger 2.0 reads it. It loads the files hledger loads and refuses the files hledger refuses, and it gives the same postings, balances and check verdicts; the journals under `Tests/SwiftLedgerTests/Conformance` pin this against hledger's own output. A format error refuses the whole load with a `LedgerError` that names the line: a line hledger cannot read (see [Unsupported directives](#unsupported-directives) for the directives), an amount, date or account name it refuses, or an entry that does not balance. What hledger finds only when it runs its checks does not stop the load, so an editor can still open the file and fix it, and `Ledger` reports it from three methods: `checkBalanceAssertions()` for balance assertions, `checkAssertRules(today:)` for `assert` rules, and `checkLots()` for lots, the cost basis hledger 2.0 tracks for a commodity with a `lots:` tag or a posting that names its lot, `10 AAPL {2026-01-15, $50}`. A file hledger loads is one with no failure from any of the three. Lines SwiftLedger reads but does not model, such as `P` prices and periodic (`~`) and automated (`=`) rules, are checked as hledger checks them and kept verbatim, so saving a journal never rewrites them. An `include` line is followed when the journal is read from a file, as hledger follows it, and each included file is written back on its own (see below). An `alias` or `apply account` line is preserved the same way and also read: a posting or an `account` line below it is booked under the name it gives, as hledger books it, so `checking` under `alias checking = Assets:Checking` posts to `Assets:Checking`, and a rebuilt entry is written with the names the file wrote. Block comments are skipped and preserved the same way: a bare `comment` line at column 0 opens one, a bare `end comment` line at column 0 closes it, end of file closes it too (text after either keyword, and ledger's `test` blocks, are refused, as hledger 2.0 refuses them), and nothing written inside one is read as data. Virtual postings are understood: `(account)` and `[account]` postings are parsed, kept apart in balancing, and written back with their delimiters. Amounts are validated rather than truncated: a number is ASCII digits with at most one decimal mark and any number of digit-group marks, or written in scientific E notation as hledger 2.0 allows (`$1E3` is a thousand), so `$0x10` and `$1x2y` are refused instead of being read as 0 and 1. Which mark divides the fraction is read out of the number as hledger reads it, so `€1.000,00` and `$1,000.00` are both a thousand and `€12,50` is twelve fifty; a lone mark with exactly three digits after it divides too, as hledger reads it, so `1,000` and `1.000` are both one, where ledger-cli would read `1,000` as a thousand. A `commodity`, `D` or `decimal-mark` directive at the margin above an amount declares the decimal mark, and every lone mark below it is read as hledger reads it, dividing when it is the declared mark or has nothing on one side of it and grouping otherwise, so under `commodity €1.000,00` both `€1.000` and `€12.50` are whole thousands; below a `decimal-mark` line, a number that divides by the other mark or writes the declared one twice is refused, as hledger 2.0 refuses it. Once an account name has ended, a `;` opens the posting's comment however few spaces precede it, since the two-space rule ends the name rather than the amount, so `$66.00 ; an expense` is an amount and a comment there as it is in both tools; a posting that writes no amount has no field for that and still needs its two spaces. A rebuilt amount is written with the decimal and group marks the file itself uses for that commodity, learned from its own amounts or stated by a `commodity` or `D` directive, which is read for the marks and the number of decimal places it states, and for the decimal mark the amounts below it are read with, and is otherwise preserved rather than consulted. How many decimal places a commodity is written with is the count most of its amounts use, lowered to the count most of its posted amounts use when that is fewer, so a journal of `33.33 EUR @ 1.0837 USD` against `-36.12 USD` writes dollars to the cent. Posted amounts lower the count and never raise it, so a single remainder written out in full does not become the style, and a commodity nothing is posted in is still read from its prices and balance assertions. Amount formatting is normalised in an entry that is rebuilt. A posting the file left without an amount, handed back as it was read, is written without one again as long as the rebuilt entry still infers the same amount for it, and a posting a balance assignment computed is written as the assignment alone, so hledger reads the saved file as SwiftLedger does. A posting built afresh in code is written with its amount. An elided amount takes the remainder of every commodity in its balancing group, as it does in both tools, so an entry that elided two commodities on one line and is rebuilt from new postings writes that account on one line per commodity. A balance assertion with no amount in front of it is a balance assignment, as it is in hledger: the posting takes whatever brings the account to the asserted balance, counted in date order over every entry in every file, and a `==` or `==*` assignment also clears the other commodities the account holds. Where ledger-cli and hledger differ on how an elided amount is inferred, hledger is the reference: an elided `(account)` posting has no group to balance against and reads as zero, rather than absorbing the real remainder. One kind of journal changes meaning on this version: an account name a file wrapped in `(…)` or `[…]` used to be a literal name and is now a virtual-posting marker, so an entry that balanced only because such a posting counted as a real one is now reported unbalanced and the file does not load. hledger reads those files the same way, which is why the reading wins over the compatibility. For the same reason a real posting built in code may not be *named* a matched pair: `Transaction.init` throws `LedgerError.unwritableAccountName` rather than write a line the parser would read back as virtual. A transaction balances the way hledger balances it. A commodity's residual counts as zero when it is at most half of the last decimal place the entry writes that commodity in, so a cash leg rounded to the cent balances a priced one; and an entry left in exactly two commodities of opposite sign, with no price, is an exchange and balances, with no cost stored or written. `Transaction.balance(of:formats:)` and `LedgerManager.balance(of:)` report this as a `BalanceVerdict` without throwing. A transaction built in code that balances only at fewer digits than the journal writes its commodity with is written at the digits its numbers need, as `hledger print` writes it, so the file loads back.

> **Deliberate limits:** a few inputs a file could hold are cut short on purpose, so that one line cannot run the app out of stack, memory or time: a query nested more than 50 deep, CSV rules function calls nested more than 100 deep, and a CSV date format with more than 64 directives are refused. Numbers are held as `Decimal`, so a number needing more than its 38 digits is not read as hledger reads it. Regular expressions, in queries, aliases and CSV rules, run on ICU's backtracking engine, so a pattern written to backtrack can take far longer than it does in hledger.

## Requirements

- Swift 6.0+
- iOS 17+ / macOS 14+

## Installation

Add to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/mkociola/SwiftLedger", from: "2.0.0"),
],
targets: [
    .target(name: "MyApp", dependencies: ["SwiftLedger"]),
]
```

Or in Xcode: **File → Add Package Dependencies…**, paste the URL above.

SwiftLedger 2.x reads a journal the way hledger 2 reads it. If your users'
journals are read by hledger 1, depend on `from: "1.2.0"` instead: the 1.x
line reads them as hledger 1 does and still takes fixes backported from 2.x.

## Quick start

### Parse an existing journal file

```swift
import SwiftLedger

let text    = try String(contentsOf: fileURL, encoding: .utf8)
let parser  = JournalParser()
let journal = try parser.parse(text)
let ledger  = Ledger(journal: journal)

// Exact-account balance
let checking = ledger.balance(for: "Assets:Checking")  // [Amount]

// Subtree total (all Expenses:* combined)
let totalExpenses = ledger.subtreeBalance(forPrefix: "Expenses")

// All transactions in a date range
let jan = ledger.transactions(
    from: JournalDate(year: 2024, month: 1, day: 1),
    to:   JournalDate(year: 2024, month: 1, day: 31)
)
```

A journal that will not load says where it gave up. The error is
`LedgerError.inJournal`, which carries the 1-based line, the header of the
entry the problem was found in, and the error itself underneath:

```swift
do {
    _ = try JournalParser().parse(text)
} catch let error as LedgerError {
    error.localizedDescription  // Line 37, "2026-02-01 Off by one": Transaction is unbalanced in $: off by 1
    error.line                  // 37
    error.withoutLocation       // .unbalancedTransaction(commodity: "$", imbalance: 1)
}
```

Match on `withoutLocation` when the cause is what matters, and read `line` when
the place is. A bad amount, price or balance assertion reports the posting's
own line; anything about the entry as a whole reports the line the entry starts
on. A `Transaction` built in code has no line to report and throws the bare
error, which is the one `withoutLocation` hands back.

A balance assertion the journal's own postings contradict does not stop the
file loading, where hledger refuses it, so that an editor can still open the
file and fix the line. `Ledger(journal:).checkBalanceAssertions()` replays the
journal the way hledger checks it and returns every failure with its entry,
the posting's index, and the asserted and the actual amount. `=`, `==`, `=*`
and `==*` are each read and written back as written.

hledger 2.0's `assert` rules, such as `assert none daily  type:A balance:<0`
and the `skip` lines under one, are kept as written and checked the same way:
one hledger refuses to read refuses the file at its line, and one that fails
is reported by `checkAssertRules(today:)`, with every period it fails in and
the rows that matched. The day relative dates count from is the caller's to
pass. Lot errors are reported the same way, by `checkLots()`. A file hledger
loads is one with no failure from any of the three checks.

### Build a ledger programmatically

```swift
var ledger = Ledger()

let tx = try Transaction(
    date:        JournalDate(year: 2024, month: 6, day: 1),
    description: "Coffee",
    postings: [
        Posting(accountName: "Expenses:Food",
                amount: Amount(quantity: 5, commodity: "$", commodityIsPrefix: true)),
        Posting(accountName: "Assets:Cash",
                amount: Amount(quantity: -5, commodity: "$", commodityIsPrefix: true)),
    ]
)
ledger.add(.transaction(tx))

// Remove a mistakenly added transaction
ledger.remove(.transaction(tx))
```

See [`Examples/sample.ledger`](Examples/sample.ledger) for a complete journal file.

## Plain-text format

```ledger
; Full-line comments start with ; # or *, and with ; alone inside an entry

; Optional account declarations
account Assets:Checking
account Income:Salary

; Transactions: DATE [=AUXDATE] [* | !] [(CODE)] DESCRIPTION [  ; comment]
;     [* | !] ACCOUNT  AMOUNT [  ; comment]
;     [* | !] ACCOUNT  (elided — computed automatically)
;     [* | !] (ACCOUNT)  AMOUNT   ; virtual: takes no part in balancing
;     [* | !] [ACCOUNT]  AMOUNT   ; balanced virtual: balances among brackets
;     [* | !] ACCOUNT  AMOUNT  ; date:DATE   ; the posting's own date, [DATE] too

2024-01-15 * Salary received
    Assets:Checking        $3200.00
    Income:Salary                     ; elided: -$3200.00 computed

2024-01-20 ! Pending refund  ; pending status
    Assets:Checking        $35.00
    Expenses:Food:Restaurants

2024-02-10 (REF-042) Freelance payment
    ; an indented full-line comment is commentary, not a posting
    Assets:Checking        800 USD
    Income:Freelance

2024-03-01 Groceries, and move the envelope
    Expenses:Food:Groceries             $60.00
    Assets:Checking
    [Assets:Checking:Envelope:Food]     -$60.00
    [Assets:Checking:Available]         $60.00
    (Reserve:Capital)                   $250.00
```

Supported:
- Dates: `2024-01-05`, `2024/1/5` or `2024.01.05`, and month and day alone
  (`1/5`) in the year a `Y`, `year` or `apply year` line sets, as hledger reads them
- Amount formats: `$100`, `-$50`, `$-50`, `100 USD`, `USD 100`, `£500.00`. A
  space between a commodity in front and its number is layout and no part of
  the name, so `USD 100` and `USD100` are one commodity, `USD`, where earlier
  versions named the first `"USD "`. A rebuilt amount gets the space back when
  most of the file's amounts in that commodity write one. A symbol holding a
  space, a digit or punctuation is written in double quotes, `10 "Mutual
  Fund"`, as hledger writes it; the quotes are no part of the name, and a
  rebuilt amount in such a commodity gets them back. A bare number is in the
  commodity a `D` line above it names, and in no commodity at all otherwise,
  written back bare, as hledger reads it; earlier versions read it as `USD`
- Status: `*` cleared, `!` pending
- Codes: `(REF-042)`
- One elided posting per balancing group — the real postings and the bracketed
  ones each infer at most one amount (computed to balance that group). An
  elided amount balances every commodity in its group, so the usual
  opening-balances entry works; a line that absorbs two commodities is stored
  as two postings of that account, one per commodity
- Virtual postings: `(account)` takes no part in balancing, `[account]` balances
  among the bracketed postings alone; the name is stored bare (`Posting.kind`
  says which it is) and written back delimited. `Posting ==` includes the kind,
  so a real posting never compares equal to a virtual one of the same account,
  and a real posting may not itself be named `(…)` or `[…]`
- `account NAME` directives (with optional type), optionally followed by `  ; comment`
- Full-line comments marked `;`, `#` or `*`, and `;` alone inside an entry, as hledger 2.0 reads them
- Inline comments after two or more spaces + `;`
- Indented full-line comments inside a transaction, kept verbatim on the
  posting above them (`Posting.trailingComments`) or on the transaction when
  they precede the first posting (`Transaction.leadingComments`)
- Block comments: a bare `comment` line at column 0 opens one, and the next
  bare `end comment` line at column 0 closes it (end of file does too). Every line between them,
  keyword lines included, is kept verbatim as a `JournalItem.directive` and
  none of it is interpreted, so a transaction written inside a block is text
  rather than data
- Line endings: Unix (`\n`) and Windows (`\r\n`). The ending is layout, so it
  is kept once for the file (`Journal.lineEnding`) rather than on every line,
  and a save puts it back on every line, the lines of an entry you rebuilt
  included. A file that mixes the two is read as the one most of its lines
  use and saved in that one throughout, which is what an editor does with
  such a file: the lines that ended the other way come back changed although
  nobody edited them. An even split is saved with Unix endings. Classic Mac
  files, ended by `\r` alone, do not load

### Unsupported directives

Every other line is kept as a `JournalItem.directive`, holding the source line
verbatim, indentation included, and is written back byte-for-byte:

```ledger
include accounts.ledger
P 2024-01-01 AAPL $185.00
commodity USD
    format $1,000.00
```

```swift
journal.directives  // ["include accounts.ledger", "P 2024-01-01 AAPL $185.00", …]
```

A line hledger refuses is refused too, with an error naming its line, so a
file SwiftLedger loads is one hledger loads. That covers a `P` line with no
date, symbol or price or with a time of day hledger cannot read, a `payee` or
`tag` line naming nothing or with text after its name, a `C`, `N`, `A` or
`bucket` line hledger cannot read, an `apply` or `end` line it does not know,
a periodic (`~`) or automated (`=`) rule whose period, query or postings it
cannot read, and an `assert` rule it cannot read. It covers a
`decimal-mark`, `D`, `commodity` or `format` line hledger cannot read
(`decimal-mark x`, `D xyz`, a `commodity` with nothing after it, a sample with
no decimal mark such as `commodity €1000`), a `commodity` line with more than a
symbol or a sample amount on it (`commodity xyz abc`, `commodity $1,000.00 x`)
and a `format` line under a `commodity` block with no sample amount, all
refused with `LedgerError.unreadableDirective`, and a line at the margin that
opens with no word hledger reads at all (`foo bar`, `decimal-markx ,`,
`commodityx`), refused with `LedgerError.parseError`.

A line holding nothing but spaces or tabs, which an auto-indenting editor
leaves behind an entry, is kept as a directive too. It reads as a blank line, so it
ends the entry above it, and it is written back with its whitespace, where
`JournalItem.blank` would write an empty line. `journal.directives` lists it
with the rest.

An indented line that no entry or directive above it owns, such as a posting
a blank line cut off from its entry, refuses the file at its line with
`LedgerError.parseError`, as hledger does.

> **`include` is followed when a journal is read from a file.**
> `PlainTextJournalStore` and `JournalParser.parse(fileAt:)` read each file an
> `include` line names at that line, as hledger does: a relative path from the
> directory of the file holding the line, `~` as the home directory, a glob
> (`*`, `?`, `[...]`, `**`) as every match in sorted order, and includes inside
> included files. An included file is read under the `alias`, `apply
> account`, `Y`, `D`, `commodity` and `decimal-mark` lines in force at the
> `include` line, and what it declares stays in it, but for its `commodity`
> lines, which stay in force below the `include` line as they do in hledger.
> `Ledger` queries and reports see every file's entries, in the order hledger
> reads them.
>
> Each file is kept as its own `Journal` in the `JournalItem.include` item of
> the line that read it, with its own layout and line endings. A new entry
> goes to the top file; an edited or removed entry is changed in the file it
> came from. Saving writes the top file and each included file edited here
> whose text changed, so an included file nobody edited keeps its bytes and
> its modification date. No file is written over a change made in another app
> since the store last read it: a save that would write such a file, the top
> file included, is refused with `LedgerError.storeError` and writes nothing,
> and `reload()` picks the change up. A file included twice cannot be edited
> in one place only: the save is refused with `LedgerError.storeError`.
>
> An `include` that cannot be followed refuses the load rather than showing
> balances that leave a file out: a path matching no file, or a file that
> cannot be opened, throws `LedgerError.unreadableInclude` (on iOS, ask for
> access to the folder holding it), and an error inside an included file is
> thrown as `LedgerError.inIncludedFile`, naming that file and its line. An
> include of CSV, SSV or TSV data, or of a rules file, reads the entries its
> rules generate, as hledger does; they are read only, and
> `LedgerManager` refuses to change one with `LedgerError.generatedEntry`. A
> rules file naming a command is refused, and nothing is ever run. An include
> hledger would read as timeclock or timedot is refused, since SwiftLedger
> does not read those formats. `JournalParser.parse(_:)` has no
> directory to look in, so it keeps an `include` line verbatim, as
> `journal.directives` shows above.


## Core concepts

### Account naming and types

Accounts are identified by name only, and no pre-registration is required. Types are inferred automatically from the top-level name segment, by the patterns hledger 2.0 uses, ignoring case:

| Root word                                  | Type           |
|--------------------------------------------|----------------|
| `Assets` / `Asset`                         | `.asset`       |
| `Liabilities` / `Liability` / `Debts` / `Debt` | `.liability` |
| `Equity`                                   | `.equity`      |
| `Income` / `Incomes` / `Revenue` / `Revenues` | `.revenue`  |
| `Expenses` / `Expense`                     | `.expense`     |
| anything else                              | `.unclassified`|

> **Important:** `BalanceSheet` and `IncomeStatement` only include accounts with a recognised type. Name your accounts `Assets:Cash`, not `Cash`, or they will not appear in reports.

Use a `type:` tag on an `account` directive to override the inferred type, as hledger reads it: a letter or a long name, on the line or on a comment line straight under it, inherited by subaccounts, from any file of the journal. `Ledger.detailedType(of:)` also tells hledger's subtypes apart (cash, conversion, gain, unrealised gain, imbalance) as a `DetailedAccountType`:

```ledger
account Cash  ; type: A
```

A type set in code is written as that tag, in front of the comment, so it wins over a `type:` tag the comment already holds, as the first one does in hledger. `AccountDirective.type` is the type the comment's first `type:` tag declares, for a parsed directive too:

```swift
let food = try AccountDirective(name: "Spending:Food", type: .expense, comment: "groceries")
// food.comment == "type: X, groceries", written `account Spending:Food  ; type: X, groceries`
```

An `account` directive is identified by the account name it declares, not by
the whole value — a directive parsed from `account NAME  ; note` carries that
comment, so a value rebuilt without it will not compare equal. Look one up, or
remove it, by name:

```swift
journal.accountDirective(named: "Expenses:Rent")        // AccountDirective?
let removed = journal.removeAccountDirective(named: "Expenses:Rent")
// `removed` carries the directive's type and comment, so appending it back
// reproduces the line verbatim, which is what an undo step needs. It lands
// at the end of the journal (or in front of a block comment left open there),
// not at the line's old position. The indented lines under the directive,
// its subdirectives, are removed with it and carried, so they come back too.
journal.append(.accountDirective(removed!))
// `removed!.renamed(to: "Expenses:Housing")` is the same declaration, comment
// and subdirectives included, for another account.
```

`Ledger` and `LedgerManager` expose the same pair; the manager's removal is
atomic like `remove(_:)` — nothing is written when the account is not declared,
and a failed save leaves the in-memory ledger untouched.

`Account` exposes helpers useful for SwiftUI tree views:

```swift
let a = Account(name: "Expenses:Food:Groceries")
a.shortName  // "Groceries"
a.parent     // "Expenses:Food"
a.type       // .expense
```

### Transaction and Posting

`Transaction` is immutable and validated on creation:

```swift
// ✅ Balanced
let tx = try Transaction(
    date:        JournalDate(year: 2024, month: 3, day: 5),
    description: "Groceries",
    postings: [
        Posting(accountName: "Expenses:Food",
                amount: Amount(quantity:  87.45, commodity: "$", commodityIsPrefix: true)),
        Posting(accountName: "Assets:Checking",
                amount: Amount(quantity: -87.45, commodity: "$", commodityIsPrefix: true)),
    ]
)

// ❌ Throws LedgerError.unbalancedTransaction
let bad = try Transaction(
    date: JournalDate(year: 2024, month: 3, day: 5),
    description: "Oops",
    postings: [
        Posting(accountName: "Expenses:Food",
                amount: Amount(quantity: 100, commodity: "$", commodityIsPrefix: true)),
        Posting(accountName: "Assets:Checking",
                amount: Amount(quantity:  -50, commodity: "$", commodityIsPrefix: true)),
    ]
)
```

**One line each:** a journal writes the description, the code, a comment, an
account name and a full-line comment on a line of its own, and SwiftLedger
writes each of them back verbatim, so none of them may hold `\n` or `\r`.
`Transaction.init` throws `LedgerError.lineBreakInField` naming the field the
break is in (`"description"`, `"postings[1].accountName"`, and so on), and
`AccountDirective.init` does the same for the name and the comment of an
`account` line. A top-level `JournalItem.comment` has no initialiser to refuse
in, so the serializer writes every line of one as a comment instead. The
parser takes the line ending off every line before it reads anything out of
it, so a file with Unix or with Windows endings never produces one of these.
A `\r` stranded anywhere else on a line is not a line ending: the file refuses
to load with the same error naming the field it landed in, rather than being
mended into text nobody wrote. On an `account` line and on a posting's line
hledger reads it as a space, and so does SwiftLedger, writing the line back
as it came.

**Read back as written:** each of those fields is also written bare into a
position the parser reads by rule, so a value that looks like the syntax
around it would come back as that syntax: a code holding `)` ends early, a
description opening `*` with no status in front of it is read as the status,
two spaces and a `;` inside a description open a comment, an account name
holding two spaces ends there, a real posting named `*…` or `!…` with no
status of its own is read as the status, and one named `;…` is a comment
line. `Transaction.init` throws
`LedgerError.syntaxInField` naming the field and the rule it broke. The rules
are positional, so the same text is fine with something written in front of
it: a cleared entry described `* Lunch` is written `* * Lunch` and reads back
as itself. A description, a comment or an account name is refused with
whitespace at either end rather than trimmed, so that what is stored is what
a reload returns.

**Signs:** amounts are signed `Decimal` values. Positive = value flowing *into* an account; negative = value flowing *out*.

**Comments:** `Posting.comment` and `Transaction.comment` hold the *inline*
comment text of their own line. Full-line comments written inside a transaction
are separate: they are stored verbatim, indentation and `;` marker
included, on `Posting.trailingComments` (comments below that posting) or
`Transaction.leadingComments` (comments above the first posting), and are
written back in place.

```swift
let tx = try JournalParser().parse("""
2024-02-10 Freelance payment
    ; invoice 42, paid late
    Assets:Checking        800 USD
    ; the client withheld nothing this time
    Income:Freelance      -800 USD
""").transactions[0]

tx.leadingComments             // ["    ; invoice 42, paid late"]
tx.postings[0].trailingComments // ["    ; the client withheld nothing this time"]
```

`Transaction` conforms to `Identifiable` (stable `id: UUID`) for safe use in SwiftUI lists.

### Amount

```swift
let price = Amount(quantity: Decimal(string: "19.99")!, commodity: "$", commodityIsPrefix: true)
let tax   = Amount(quantity: Decimal(string: "1.60")!,  commodity: "$", commodityIsPrefix: true)
let total = price + tax        // $21.59 — exact Decimal arithmetic, no floating-point error

// Different commodities: precondition failure (programmer error, not recoverable)
// let bad = usd + eur         // ← crashes with a clear message

let scaled = price * 3         // $59.97
```

Group a collection by commodity:

```swift
let postings: [Posting] = ...
let nets = postings.map(\.amount).netByCommodity()  // one Amount per commodity
```

### JournalDate

`JournalDate` is a timezone-free year/month/day value — it avoids the off-by-one errors that `Foundation.Date` can introduce near midnight with timezone conversions.

```swift
let d = JournalDate(year: 2024, month: 6, day: 15)
JournalDate.today   // today's local date
```

## Balance queries

All queries are on `Ledger`, which is a pure value type and can be snapshotted or passed across threads freely.

```swift
// Exact account
let balance: [Amount] = ledger.balance(for: "Assets:Checking")

// Subtree total (e.g. all Expenses:Food:* plus Expenses:Food itself)
let foodTotal: [Amount] = ledger.subtreeBalance(forPrefix: "Expenses:Food")

// All balances as of a date
let snapshot = ledger.allBalances(asOf: JournalDate(year: 2024, month: 12, day: 31))

// Transactions for one account.
// All three queries below return results sorted by date, ties broken by
// original document order. Use `ledger.journal.transactions` for the
// journal's own document order.
let txs = ledger.transactions(for: "Assets:Checking")

// Transactions in subtree
let expTxs = ledger.transactions(forPrefix: "Expenses")

// Date range
let q1 = ledger.transactions(
    from: JournalDate(year: 2024, month: 1, day: 1),
    to:   JournalDate(year: 2024, month: 3, day: 31)
)
```

## Reports

All reports are pure value types computed from a `Ledger` snapshot.

### BalanceSheet

```swift
let bs = BalanceSheet(ledger: ledger)
print(bs.isBalanced)  // true for any well-formed double-entry journal

for entry in bs.assets {
    let qty = entry.quantity(for: "$") ?? 0
    print(entry.account.shortName, qty)
}
// Also: bs.liabilities, bs.equity
```

`BalanceSheet` accepts an optional `asOf: JournalDate` to show the position at a past date.

### IncomeStatement

```swift
let statement = IncomeStatement(
    ledger: ledger,
    from: JournalDate(year: 2024, month: 1, day: 1),
    to:   JournalDate(year: 2024, month: 12, day: 31)
)

for entry in statement.revenues  { print(entry.account.name, entry.amounts) }
for entry in statement.expenses  { print(entry.account.name, entry.amounts) }
print(statement.netIncome)  // [Amount] per commodity
```

### BalanceMatrix

A per-account, per-period matrix — the single-pass primitive behind
multi-period (hledger-style `balance -M`) reports:

```swift
let matrix = ledger.balanceMatrix(
    bucketStarts: [
        JournalDate(year: 2024, month: 1, day: 1),
        JournalDate(year: 2024, month: 2, day: 1),
        JournalDate(year: 2024, month: 3, day: 1),
    ],
    to: JournalDate(year: 2024, month: 3, day: 31)
)

for row in matrix.rows {              // sorted by account name
    print(row.account.name, row.opening, row.changes)
    print(row.endingBalances())       // closing balance per bucket
}

matrix["Assets:Checking"]?.endingBalance()
```

Bucket `i` covers `bucketStarts[i]` through the day before `bucketStarts[i + 1]`;
the last bucket runs through `to` inclusive. `opening` nets every posting dated
strictly before the first bucket start, so cumulative and historical views come
out of one scan. Netted amounts keep their zeros: a bucket whose postings cancel
out is `[Amount(0, …)]`, distinct from the `[]` of a bucket with no postings.

The optional `including` predicate sees **whole transactions** — one it rejects
contributes nothing anywhere, `opening` included, and an account named only by
rejected transactions gets no row. A single-bucket matrix with a predicate is
therefore a *filtered* income statement or balance sheet, which neither report
type offers on its own:

```swift
let cleared = ledger.balanceMatrix(
    bucketStarts: [start], to: end, including: { $0.status == .cleared }
)
```

`subtreeBalanceSeries(forPrefix:from:to:)` and
`incomeStatementSeries(bucketStarts:to:)` remain the cheaper choices for their
special cases — one subtree's daily closing balances, and unfiltered
revenue/expense totals — since neither builds per-account rows.

### AccountStatement

Running balance for one account, useful for a bank-statement view. Lines are
chronological — ordered by date, ties broken by document order — so each
`runningBalance` is the account's balance as of that posting:

```swift
let stmt = AccountStatement(ledger: ledger, accountName: "Assets:Checking")

for line in stmt.lines {
    print(line.transaction.date, line.transaction.description)
    print("  posting:", line.posting.amount)
    print("  balance:", line.runningBalance)
}
```

### AccountBalance

Reports return `[AccountBalance]`. Each value has:

```swift
entry.account          // Account — name, type, shortName, parent
entry.amounts          // [Amount] — one per commodity
entry.quantity(for: "$")  // Decimal? — convenience accessor
```

## Persistence

Implement `LedgerStore` to plug in any storage backend:

```swift
public protocol LedgerStore: Sendable {
    func load() throws -> Ledger
    func save(_ ledger: Ledger) throws
}
```

### PlainTextJournalStore

Reads and writes a `.ledger` file on disk, with the files its `include` lines
name, writing each changed file to a temporary file first and moving it into
place:

```swift
let store   = PlainTextJournalStore(url: fileURL)
let manager = try LedgerManager(store: store)
```

### InMemoryLedgerStore

Non-persistent, in-memory store — ideal for unit tests and SwiftUI previews:

```swift
let store = InMemoryLedgerStore(ledger: .sampleData)

#Preview {
    LedgerView(store: store)
}
```

### Custom store (SwiftData / CloudKit)

```swift
actor SwiftDataStore: LedgerStore {
    func load() throws -> Ledger {
        // fetch from SwiftData, build Journal, return Ledger
    }
    func save(_ ledger: Ledger) throws {
        // serialize ledger.journal.items, persist via SwiftData
    }
}
```

## Concurrency

`LedgerManager` is a `final class` — it owns a `Ledger` and an optional store, persisting changes automatically after each mutation.

```swift
// init throws if store.load() fails
let manager = try LedgerManager(store: PlainTextJournalStore(url: fileURL))

// queries — synchronous
let txs = manager.transactions(forPrefix: "Expenses")
let bs  = manager.balanceSheet()

// mutations — throws if store.save fails
try manager.add(.transaction(tx))
try manager.remove(.transaction(tx))

// reload from disk (e.g. after external edit)
try manager.reload()
```

The same query API is available directly on `Ledger` for cases where persistence is not needed.

## Running the tests

```bash
swift test
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for development setup (pre-commit hooks, etc.).

## License

MIT — see [LICENSE](LICENSE).

