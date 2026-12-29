#!/usr/bin/env bash
# Regenerates the hledger conformance fixtures, from two sets of journals:
#
#   conformance  the journals under Tests/SwiftLedgerTests/Conformance, whose
#                fixtures sit beside them
#   examples     hledger's own examples, from the submodule at
#                Examples/hledger, whose fixtures go under
#                Tests/SwiftLedgerTests/HledgerExamples at the same path. NAME
#                keeps the extension there, since sample.journal and sample.j1
#                are two files
#
# Name one of them to regenerate only that set.
#
# For every NAME.journal (files starting with "_" are parts other journals
# include and are skipped) this writes either:
#
#   NAME.print.json    what hledger reads, as `print --lots -x` shows it:
#                      every transaction, every posting, every amount, with
#                      elided amounts filled in, costs inferred, a posting
#                      that takes from several lots split per lot and gain
#                      postings generated, projected down to the fields the
#                      test compares; a posting's secondary date, an amount's
#                      cost basis, how the lot engine read the posting and
#                      whether it generated or split it only where there is
#                      one, so the fixtures written before they were compared
#                      still hold
#   NAME.balance.json  hledger's flat balance report, one row per account
#   NAME.lots.json     the same with lot subaccounts shown, `balance --lots`,
#                      only where it differs from NAME.balance.json
#
# or, when hledger refuses the file:
#
#   NAME.check.txt     hledger's message, when it loads the file with
#                      assertions and lots ignored (-I), or with assertions
#                      alone ignored, and only a check fails, which
#                      SwiftLedger reports from Ledger's checks
#   NAME.error.txt     hledger's message, when it refuses the file either way
#
# with this checkout's path removed. A file that only `-I` refuses is read
# with lots on, as SwiftLedger reads it: hledger 2.0 balances an entry by
# its lots then.
#
# Quantities are kept as hledger's exact decimal mantissa and place count, so
# the fixtures never round and the test compares values, never text.
#
# Requires hledger and jq. The tests themselves need neither: they read the
# committed fixtures. Run this after adding or editing a journal, and commit
# the result; hledger-version.txt records which hledger produced it.
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"
tests="$root/Tests/SwiftLedgerTests"

PRINT_FILTER='[ .[] | {
  date: .tdate,
  date2: .tdate2,
  status: .tstatus,
  code: .tcode,
  description: .tdescription,
  postings: [ .tpostings[] | {
    account: .paccount,
    kind: .preal,
    status: .pstatus,
    date: .pdate,
    date2: .pdate2,
    amounts: [ .pamount[] | {
      commodity: .acommodity,
      mantissa: .aquantity.decimalMantissa,
      places: .aquantity.decimalPlaces,
      cost: (if .acost == null then null else {
        total: (.acost.tag == "TotalCost"),
        commodity: .acost.contents.acommodity,
        mantissa: .acost.contents.aquantity.decimalMantissa,
        places: .acost.contents.aquantity.decimalPlaces
      } end),
      basis: (if .acostbasis == null then null else {
        date: .acostbasis.cbDate,
        label: .acostbasis.cbLabel,
        commodity: .acostbasis.cbCost.acommodity,
        mantissa: .acostbasis.cbCost.aquantity.decimalMantissa,
        places: .acostbasis.cbCost.aquantity.decimalPlaces
      } end)
    } | if .basis == null then del(.basis) else . end ],
    assertion: (if .pbalanceassertion == null then null else {
      commodity: .pbalanceassertion.baamount.acommodity,
      mantissa: .pbalanceassertion.baamount.aquantity.decimalMantissa,
      places: .pbalanceassertion.baamount.aquantity.decimalPlaces,
      total: .pbalanceassertion.batotal,
      inclusive: .pbalanceassertion.bainclusive
    } end),
    generated: any(.ptags[]; .[0] == "_generated-posting"),
    ptype: ([ .ptags[] | select(.[0] == "_ptype") | .[1] ] | first),
    split: any(.ptags[]; .[0] == "_lotsplit-posting"),
    parentAssertion: any(.ptags[]; .[0] == "_lot-parent-assertion")
  } | if .date2 == null then del(.date2) else . end
    | if .generated then . else del(.generated) end
    | if .ptype == null then del(.ptype) else . end
    | if .split then . else del(.split) end
    | if .parentAssertion then . else del(.parentAssertion) end ]
} ]'

BALANCE_FILTER='[ .[0][] | {
  account: .[0],
  amounts: [ .[3][] | {
    commodity: .acommodity,
    mantissa: .aquantity.decimalMantissa,
    places: .aquantity.decimalPlaces
  } ]
} ]'

# Writes the fixtures of the journal $1, a path from the current directory, as
# $2.print.json and so on.
write_fixtures() {
  local journal="$1" out="$2" error
  rm -f "$out.print.json" "$out.balance.json" "$out.lots.json" "$out.check.txt" "$out.error.txt"

  if error=$(hledger -f "$journal" print --lots -x -O json 2>&1 >"$out.print.raw"); then
    jq --indent 2 "$PRINT_FILTER" "$out.print.raw" > "$out.print.json"
    hledger -f "$journal" balance --flat -N -O json | jq --indent 2 "$BALANCE_FILTER" > "$out.balance.json"
    hledger -f "$journal" balance --lots --flat -N -O json | jq --indent 2 "$BALANCE_FILTER" > "$out.lots.json"
    if cmp -s "$out.balance.json" "$out.lots.json"; then rm "$out.lots.json"; fi
    echo "ok     $journal"
  elif hledger -f "$journal" print -I >/dev/null 2>&1 \
    || hledger -f "$journal" print --ignore-assertions >/dev/null 2>&1; then
    printf '%s\n' "$error" | sed "s|$PWD/||g" > "$out.check.txt"
    echo "check  $journal"
  else
    printf '%s\n' "$error" | sed "s|$PWD/||g" > "$out.error.txt"
    echo "error  $journal"
  fi
  rm -f "$out.print.raw"
}

conformance() {
  cd "$tests/Conformance"
  hledger --version > hledger-version.txt
  for journal in *.journal; do
    case "$journal" in _*) continue ;; esac
    write_fixtures "$journal" "${journal%.journal}"
  done
}

examples() {
  if [ ! -d "$root/Examples/hledger/examples" ]; then
    echo "hledger's examples are missing: git submodule update --init --checkout Examples/hledger" >&2
    exit 1
  fi
  cd "$root/Examples/hledger/examples"
  # Some examples leave the year out of their dates, which hledger reads as
  # this year. HledgerExampleTests reads them in the same one.
  hledger() { command hledger --today=2026-01-01 "$@"; }
  rm -rf "$tests/HledgerExamples"
  # The extensions HledgerExampleTests looks for.
  find . -type f \( -name '*.journal' -o -name '*.hledger' -o -name '*.ledger' \
    -o -name '*.j' -o -name '*.j1' -o -name '*.journaldc' -o -name '*.dat' \) | sed 's|^\./||' | sort |
    while IFS= read -r journal; do
      mkdir -p "$tests/HledgerExamples/$(dirname "$journal")"
      write_fixtures "$journal" "$tests/HledgerExamples/$journal"
    done
}

case "${1:-all}" in
  conformance) conformance ;;
  examples) examples ;;
  all) (conformance); (examples) ;;
  *) echo "usage: $0 [conformance|examples]" >&2; exit 2 ;;
esac
