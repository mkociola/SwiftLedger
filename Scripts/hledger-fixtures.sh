#!/usr/bin/env bash
# Regenerates the hledger conformance fixtures under
# Tests/SwiftLedgerTests/Conformance from the journals kept there.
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

cd "$(dirname "$0")/../Tests/SwiftLedgerTests/Conformance"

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

hledger --version > hledger-version.txt

for journal in *.journal; do
  name="${journal%.journal}"
  case "$name" in _*) continue ;; esac
  rm -f "$name.print.json" "$name.balance.json" "$name.lots.json" "$name.check.txt" "$name.error.txt"

  if error=$(hledger -f "$journal" print --lots -x -O json 2>&1 >"$name.print.raw"); then
    jq --indent 2 "$PRINT_FILTER" "$name.print.raw" > "$name.print.json"
    hledger -f "$journal" balance --flat -N -O json | jq --indent 2 "$BALANCE_FILTER" > "$name.balance.json"
    hledger -f "$journal" balance --lots --flat -N -O json | jq --indent 2 "$BALANCE_FILTER" > "$name.lots.json"
    if cmp -s "$name.balance.json" "$name.lots.json"; then rm "$name.lots.json"; fi
    echo "ok     $name"
  elif hledger -f "$journal" print -I >/dev/null 2>&1 \
    || hledger -f "$journal" print --ignore-assertions >/dev/null 2>&1; then
    printf '%s\n' "$error" | sed "s|$PWD/||g" > "$name.check.txt"
    echo "check  $name"
  else
    printf '%s\n' "$error" | sed "s|$PWD/||g" > "$name.error.txt"
    echo "error  $name"
  fi
  rm -f "$name.print.raw"
done
